#!/usr/bin/env python3
"""Decisions for the fleet AV1 encode. No host, no ffmpeg."""

from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

import media_optimize_plan as plan

ROOT = Path(__file__).resolve().parents[1]
TDARR = (
    ROOT
    / "collections/ansible_collections/fleet/debian_guest/roles/apps/files/tdarr"
)
CLASSIFY = TDARR / "fleet_classify.js"
FLOW_JSON = TDARR / "flows/fleet-av1.json"
ATTACH = TDARR / "attach_fleet_av1_flow.py"
ENCODE = TDARR / "fleet_run_ffmpeg.js"
REQUEUE = TDARR / "requeue_gpu_false_skips.py"
REQUEUE_ERRORS = TDARR / "requeue_transcode_errors.py"
REQUIRE_PATCH = TDARR / "tdarr_require_patch.js"
NODE_RUN = TDARR / "tdarr_node_run"
BIND_HELPER = TDARR / "tdarr_bind_node_workdirs.sh"
UNBIND_HELPER = TDARR / "tdarr_unbind_node_workdirs.sh"


def _video(**extra):
    base = {
        "index": 0,
        "codec_type": "video",
        "codec_name": "hevc",
        "profile": "Main 10",
        "height": 2160,
        "pix_fmt": "yuv420p10le",
        "color_transfer": "smpte2084",
        "bit_rate": "20000000",
    }
    base.update(extra)
    return base


def _audio(index, codec, channels, lang="eng"):
    return {
        "index": index,
        "codec_type": "audio",
        "codec_name": codec,
        "channels": channels,
        "tags": {"language": lang},
    }


def _probe(*streams, bit_rate="25000000"):
    return {"streams": list(streams), "format": {"duration": "100.0", "bit_rate": bit_rate}}


def _av1(**extra):
    base = _video(codec_name="av1", profile="Main", pix_fmt="yuv420p10le")
    base.update(extra)
    return base


def _opus_pair():
    return (_audio(1, "opus", 6), _audio(2, "opus", 2))


class PlanTests(unittest.TestCase):
    def test_remux_dts_needs_encode(self) -> None:
        probe = _probe(
            _video(codec_name="hevc", bit_rate="64000000"),
            _audio(1, "dts", 8),
            {"index": 2, "codec_type": "subtitle", "codec_name": "hdmv_pgs_subtitle"},
        )
        need, reason = plan.needs_encode(probe, "Remux-2160p")
        self.assertTrue(need)
        self.assertIn("remux", reason)

    def test_compliant_remux_label_is_left_alone(self) -> None:
        probe = _probe(_av1(), *_opus_pair())
        need, reason = plan.needs_encode(probe, "Remux-2160p")
        self.assertFalse(need)
        self.assertIn("meets", reason)

    def test_hevc_under_cap_still_needs_encode(self) -> None:
        probe = _probe(_video(), *_opus_pair())
        need, reason = plan.needs_encode(probe)
        self.assertTrue(need)
        self.assertIn("av1", reason)

    def test_pgs_and_high_bitrate_and_wrong_audio_need_encode(self) -> None:
        pgs = _probe(
            _av1(),
            *_opus_pair(),
            {"index": 3, "codec_type": "subtitle", "codec_name": "hdmv_pgs_subtitle"},
        )
        self.assertTrue(plan.needs_encode(pgs)[0])
        hot = _probe(_av1(bit_rate="80000000"), *_opus_pair(), bit_rate="82000000")
        self.assertTrue(plan.needs_encode(hot)[0])
        ac3 = _probe(_av1(), _audio(1, "ac3", 6))
        self.assertTrue(plan.needs_encode(ac3)[0])
        stereo_ok = _probe(
            _av1(pix_fmt="yuv420p", color_transfer="bt709", bit_rate="8000000"),
            _audio(1, "opus", 2),
            bit_rate="9000000",
        )
        self.assertFalse(plan.needs_encode(stereo_ok)[0])

    def test_under_cap_hevc_is_encoded(self) -> None:
        probe = _probe(
            _video(),
            _audio(1, "truehd", 8),
            {"index": 4, "codec_type": "subtitle", "codec_name": "hdmv_pgs_subtitle"},
            {"index": 5, "codec_type": "subtitle", "codec_name": "subrip"},
        )
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        self.assertEqual(args[args.index("-c:v") + 1], "av1_qsv")
        self.assertIn("-map_metadata", args)
        self.assertEqual(args[args.index("-map_metadata") + 1], "-1")
        self.assertNotIn("hevc_qsv", args)
        self.assertNotIn("hvc1", args)
        self.assertIn("libopus", args)
        self.assertIn("384k", args)
        self.assertIn("128k", args)
        self.assertEqual(args[args.index("-mapping_family:a:0") + 1], "1")
        self.assertIn("0:5", args)
        self.assertNotIn("0:4", args)

    def test_under_cap_av1_copies_video(self) -> None:
        probe = _probe(
            _av1(),
            _audio(1, "truehd", 8),
        )
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        self.assertEqual(args[args.index("-c:v") + 1], "copy")
        self.assertNotIn("av1_qsv", args)
        self.assertIn("libopus", args)

    def test_over_cap_uses_36_40(self) -> None:
        probe = _probe(
            _video(bit_rate="64000000"),
            _audio(1, "truehd", 8),
        )
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        self.assertIn("av1_qsv", args)
        self.assertNotIn("-global_quality:v", args)
        self.assertNotIn("hevc_qsv", args)
        self.assertIn("36000000", args)
        self.assertIn("40000000", args)
        self.assertNotIn("-pix_fmt", args)
        self.assertNotIn("main10", args)

    def test_low_bitrate_h264_is_clamped_to_source(self) -> None:
        probe = _probe(
            _video(codec_name="h264", profile="High", pix_fmt="yuv420p", color_transfer="bt709", bit_rate="8000000"),
            _audio(1, "aac", 2),
        )
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        self.assertIn("av1_qsv", args)
        self.assertIn("7200000", args)
        self.assertIn("8000000", args)
        self.assertNotIn("40000000", args)
        self.assertNotIn("-pix_fmt", args)

    def test_missing_stream_bitrate_is_calculated(self) -> None:
        video = _video(codec_name="h264", profile="High", pix_fmt="yuv420p", color_transfer="bt709")
        del video["bit_rate"]
        probe = _probe(video, _audio(1, "aac", 2))
        probe["format"] = {"duration": "10.0", "size": "10000000"}
        self.assertEqual(plan.resolved_video_bps(probe), 8_000_000)
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        self.assertIn("8000000", args)
        self.assertIn("7200000", args)

    def test_missing_size_is_left_alone(self) -> None:
        video = _video(codec_name="h264", profile="High", pix_fmt="yuv420p", color_transfer="bt709")
        del video["bit_rate"]
        probe = _probe(video, _audio(1, "aac", 2))
        probe["format"] = {}
        need, reason = plan.needs_encode(probe)
        self.assertFalse(need)
        self.assertIn("cannot calculate", reason)

    def test_verify_rejects_short_duration(self) -> None:
        source = _probe(_video(codec_name="hevc"), _audio(1, "truehd", 8))
        output = _probe(_av1(), *_opus_pair())
        output["format"]["duration"] = "10.0"
        ok, reason = plan.verify(source, output, None)
        self.assertFalse(ok)
        self.assertIn("duration", reason)

    def test_decide_cli_exit_codes(self) -> None:
        probe = _probe(
            _av1(pix_fmt="yuv420p", color_transfer="bt709", bit_rate="8000000"),
            _audio(1, "opus", 2),
            bit_rate="9000000",
        )
        raw = json.dumps(probe)
        buf = io.StringIO()
        old = sys.stdin
        sys.stdin = io.StringIO(raw)
        try:
            with redirect_stdout(buf):
                rc = plan.main(["decide"])
        finally:
            sys.stdin = old
        self.assertEqual(rc, 0)
        self.assertIn("meets", buf.getvalue())

    def test_ten_bit_sdr_is_not_tagged_pq(self) -> None:
        probe = _probe(
            _video(
                codec_name="h264",
                profile="High 10",
                pix_fmt="yuv420p10le",
                color_transfer="bt709",
                color_primaries="bt709",
                color_space="bt709",
                bit_rate="70000000",
            ),
            _audio(1, "dts", 6),
        )
        self.assertEqual(plan.hdr_kind(plan.video_stream(probe)), "sdr")
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        self.assertIn("bt709", args)
        self.assertNotIn("smpte2084", args)
        self.assertNotIn("-pix_fmt", args)
        self.assertNotIn("main10", args)
        output = _probe(
            _av1(
                pix_fmt="yuv420p10le",
                color_transfer="bt709",
                color_primaries="bt709",
                color_space="bt709",
                bit_rate="20000000",
            ),
            *_opus_pair(),
        )
        ok, reason = plan.verify(probe, output, None)
        self.assertTrue(ok, reason)
        washed = _probe(
            _av1(bit_rate="20000000"),
            *_opus_pair(),
        )
        ok, reason = plan.verify(probe, washed, None)
        self.assertFalse(ok)
        self.assertIn("transfer", reason)

    def test_ten_bit_without_transfer_is_not_hdr(self) -> None:
        video = _video(
            codec_name="h264",
            profile="High 10",
            pix_fmt="yuv420p10le",
            bit_rate="70000000",
        )
        video["color_transfer"] = ""
        video["color_primaries"] = ""
        probe = _probe(video, _audio(1, "dts", 6))
        self.assertEqual(plan.hdr_kind(plan.video_stream(probe)), "sdr")
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        self.assertNotIn("smpte2084", args)
        self.assertNotIn("-pix_fmt", args)
        self.assertNotIn("main10", args)

    def test_dolby_vision_profile_5_is_left_alone(self) -> None:
        video = _video(codec_name="hevc", bit_rate="40000000")
        video["color_transfer"] = ""
        video["side_data_list"] = [
            {
                "side_data_type": "DOVI configuration record",
                "dv_profile": 5,
                "dv_bl_signal_compatibility_id": 0,
            }
        ]
        probe = _probe(video, *_opus_pair())
        self.assertEqual(plan.hdr_kind(plan.video_stream(probe)), "refuse")
        need, reason = plan.needs_encode(probe)
        self.assertFalse(need)
        self.assertIn("dolby vision", reason)
        with self.assertRaises(ValueError):
            plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)

    def test_dolby_vision_profile_5_with_pq_tag_is_left_alone(self) -> None:
        video = _video(codec_name="hevc", color_transfer="smpte2084", bit_rate="40000000")
        video["side_data_list"] = [
            {
                "side_data_type": "DOVI configuration record",
                "dv_profile": 5,
                "dv_bl_signal_compatibility_id": 0,
            }
        ]
        probe = _probe(video, _audio(1, "truehd", 8))
        self.assertEqual(plan.hdr_kind(plan.video_stream(probe)), "refuse")
        need, reason = plan.needs_encode(probe)
        self.assertFalse(need)
        self.assertIn("dolby vision", reason)

    def test_dolby_vision_compatibility_4_is_hlg(self) -> None:
        video = _video(codec_name="hevc", bit_rate="70000000")
        video["color_transfer"] = ""
        video["side_data_list"] = [
            {
                "side_data_type": "DOVI configuration record",
                "dv_profile": 8,
                "dv_bl_signal_compatibility_id": 4,
            }
        ]
        self.assertEqual(plan.hdr_kind(video), "hlg")
        args = plan.ffmpeg_args("/src.mkv", _probe(video, _audio(1, "dts", 6)), "/out.mkv", None)
        self.assertIn("arib-std-b67", args)
        self.assertNotIn("smpte2084", args)

    def test_classify_transcribes_the_planner(self) -> None:
        text = CLASSIFY.read_text()
        self.assertIn("40000000", text)
        self.assertIn("av1_qsv", text)
        self.assertIn("libopus", text)
        self.assertIn("mapping_family", text)
        self.assertIn("384k", text)
        self.assertIn("128k", text)
        self.assertIn("language=", text)
        self.assertNotIn("-pix_fmt", text)
        self.assertNotIn("hevc_qsv", text)
        self.assertNotIn("eac3", text)
        flow = FLOW_JSON.read_text()
        self.assertIn('"hardwareEncoder": "av1_qsv"', flow)
        self.assertNotIn("requireReview", flow)
        self.assertIn('"source": "fPerms", "sourceHandle": "1", "target": "fReplace"', flow)
        self.assertIn("/mnt/nfs/media/arr-stack/tdarr/backup", flow)
        self.assertIn('"lessThan": "100.5"', flow)
        self.assertNotIn("Tdarr_Plugin_fleet_hevc", flow)
        self.assertNotIn("ffmpegCommandExecute", flow)
        self.assertNotIn("ffmpegCommandStart", flow)
        self.assertIn('"sourceHandle": "2", "target": "fNoGpu"', flow)
        self.assertIn('"sourceHandle": "2", "target": "fSkip"', flow)
        self.assertIn('"sourceHandle": "3", "target": "fRefuse"', flow)
        self.assertIn('"source": "fClassify", "sourceHandle": "1", "target": "fBackup"', flow)
        patch = REQUIRE_PATCH.read_text()
        self.assertIn("tdarr-workDir", patch)
        self.assertIn("path.resolve(id)", patch)
        run = NODE_RUN.read_text()
        self.assertIn("/proc/self/mountinfo", run)
        self.assertIn('$5 == "/app/Tdarr_Node"', run)
        self.assertNotIn("/temp/.node-bind-ready", run)
        self.assertIn("exec /app/Tdarr_Node/Tdarr_Node", run)
        self.assertNotIn("s6-setuidgid abc", run)
        self.assertNotIn("symlink farm", run)
        bind = BIND_HELPER.read_text()
        self.assertIn("mount --bind", bind)
        self.assertIn("/temp/node-home", bind)
        self.assertIn("cp -a", bind)
        self.assertIn("node-home.new", bind)
        self.assertIn("/proc/${cid}/root/app/Tdarr_Node/", bind)
        self.assertIn("nsenter -t", bind)
        self.assertIn("-m -U", bind)
        self.assertIn("State.Status", bind)
        self.assertIn("/proc/${pid}/ns/mnt", bind)
        self.assertIn(".image-id", bind)
        self.assertNotIn(": > /temp/.node-bind-ready", bind)
        unbind = UNBIND_HELPER.read_text()
        self.assertIn("umount -l", unbind)
        self.assertIn("podman stop", unbind)
        for path in (NODE_RUN, BIND_HELPER, UNBIND_HELPER):
            with self.subTest(script=path.name):
                subprocess.run(["bash", "-n", str(path)], check=True)

    def test_languages_are_written_after_metadata_strip(self) -> None:
        sub = {
            "index": 5,
            "codec_type": "subtitle",
            "codec_name": "subrip",
            "tags": {"language": "spa"},
        }
        probe = _probe(_video(), _audio(1, "truehd", 8, lang="en"), sub)
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        tail = args[args.index("-map_metadata") :]
        self.assertEqual(tail.count("language=eng"), 2)
        self.assertIn("language=spa", tail)

    def test_classify_runs_against_probe_fixtures(self) -> None:
        node = shutil.which("node")
        self.assertIsNotNone(node, "node is required; it is in packages.ci-tools")
        script = r"""
const { classifyAndPlan } = require(process.argv[1]);
const cases = JSON.parse(process.argv[2]);
for (const item of cases) {
  let result;
  try {
    result = classifyAndPlan(item.probe);
  } catch (err) {
    console.error(item.name, err);
    process.exit(2);
  }
  if (result.process !== item.process) {
    console.error(item.name, "process", result.process, result.reason);
    process.exit(3);
  }
  const joined = [...(result.inputArgs || []), ...(result.outputArgs || [])].join(" ");
  if (joined.includes("-pix_fmt")) {
    console.error(item.name, "pix_fmt", joined);
    process.exit(4);
  }
  for (const needle of item.needles || []) {
    if (!joined.includes(needle)) {
      console.error(item.name, "missing", needle, joined);
      process.exit(5);
    }
  }
  for (const needle of item.forbidden || []) {
    if (joined.includes(needle)) {
      console.error(item.name, "forbidden", needle, joined);
      process.exit(6);
    }
  }
  if (item.reasonIncludes && !(result.reason || "").includes(item.reasonIncludes)) {
    console.error(item.name, "reason", result.reason);
    process.exit(7);
  }
}
"""
        hdr = _probe(
            _video(bit_rate="70000000", avg_frame_rate="24000/1001"),
            _audio(1, "truehd", 8, lang="eng"),
            {
                "index": 2,
                "codec_type": "subtitle",
                "codec_name": "subrip",
                "tags": {"language": "spa"},
            },
        )
        stereo = _probe(
            _video(
                codec_name="h264",
                profile="High",
                pix_fmt="yuv420p",
                color_transfer="bt709",
                bit_rate="8000000",
            ),
            _audio(1, "aac", 2, lang="en"),
        )
        done = _probe(
            _av1(pix_fmt="yuv420p", color_transfer="bt709", bit_rate="8000000"),
            _audio(1, "opus", 2, lang="eng"),
            bit_rate="9000000",
        )
        ten_bit_sdr = _probe(
            _video(
                codec_name="hevc",
                profile="Main 10",
                pix_fmt="yuv420p10le",
                color_transfer="bt709",
                bit_rate="20000000",
            ),
            _audio(1, "aac", 2, lang="eng"),
        )
        hlg = _probe(
            _video(
                codec_name="hevc",
                bit_rate="50000000",
                color_transfer="arib-std-b67",
            ),
            _audio(1, "truehd", 8, lang="eng"),
        )
        dv = _probe(
            {
                **_video(codec_name="hevc", bit_rate="70000000"),
                "side_data_list": [
                    {
                        "side_data_type": "DOVI configuration record",
                        "dv_profile": 5,
                        "dv_bl_signal_compatibility_id": 0,
                    }
                ],
            },
            _audio(1, "truehd", 8),
        )
        no_audio = _probe(_video())
        pgs_only_fix = _probe(
            _av1(pix_fmt="yuv420p", color_transfer="bt709", bit_rate="8000000"),
            _audio(1, "opus", 2, lang="eng"),
            {
                "index": 2,
                "codec_type": "subtitle",
                "codec_name": "hdmv_pgs_subtitle",
            },
            bit_rate="9000000",
        )
        cases = [
            {
                "name": "hdr",
                "probe": hdr,
                "process": True,
                "needles": [
                    "language=eng",
                    "language=spa",
                    "av1_qsv",
                    "36000000",
                    "40000000",
                    "384k",
                    "128k",
                ],
            },
            {
                "name": "stereo",
                "probe": stereo,
                "process": True,
                "needles": ["language=eng", "av1_qsv", "-ac:a:0", "2"],
                "forbidden": ["384k"],
            },
            {"name": "done", "probe": done, "process": False, "needles": []},
            {
                "name": "ten_bit_sdr",
                "probe": ten_bit_sdr,
                "process": True,
                "needles": ["av1_qsv", "bt709"],
                "forbidden": ["smpte2084"],
            },
            {
                "name": "hlg",
                "probe": hlg,
                "process": True,
                "needles": ["arib-std-b67", "av1_qsv"],
            },
            {
                "name": "dv5",
                "probe": dv,
                "process": False,
                "reasonIncludes": "dolby vision",
            },
            {
                "name": "no_audio",
                "probe": no_audio,
                "process": False,
                "reasonIncludes": "no audio",
            },
            {
                "name": "pgs",
                "probe": pgs_only_fix,
                "process": True,
                "needles": ["-c:v", "copy"],
                "forbidden": ["hdmv_pgs_subtitle"],
            },
        ]
        subprocess.run(
            [node, "-e", script, str(CLASSIFY), json.dumps(cases)],
            check=True,
            text=True,
        )

    def test_encode_cli_keeps_maps_without_execute_streams(self) -> None:
        """Old apply marked every stream removed; Execute then threw.

        The encode helper must build a full ffmpeg argv with -map itself.
        """
        node = shutil.which("node")
        self.assertIsNotNone(node, "node is required; it is in packages.ci-tools")
        script = r"""
const enc = require(process.argv[1]);
const inputArgs = ['-init_hw_device', 'vaapi=va:/dev/dri/renderD128,driver=iHD'];
const outputArgs = ['-map', '0:v:0', '-c:v', 'av1_qsv', '-map', '0:1', '-c:a:0', 'libopus'];
const spawnArgs = enc.buildSpawnArgs('/in.mkv', '/out.mkv', inputArgs, outputArgs);
if (!spawnArgs.includes('-i') || !spawnArgs.includes('/in.mkv')) {
  console.error('missing input', spawnArgs);
  process.exit(2);
}
if (!spawnArgs.includes('-map') || !spawnArgs.includes('0:v:0')) {
  console.error('missing map', spawnArgs);
  process.exit(3);
}
if (spawnArgs.includes('removed')) {
  console.error('unexpected removed', spawnArgs);
  process.exit(4);
}
// Simulate Execute 1.0.0's removed-stream filter: a zero-length streams
// list would throw. Our path never builds that list.
const executeWouldThrow = (streams) => streams.filter((s) => !s.removed).length === 0;
if (!executeWouldThrow([{ removed: true }, { removed: true }])) {
  console.error('fixture for Execute guard is wrong');
  process.exit(5);
}
if (String(enc).includes('removed = true') || /removed\s*=\s*true/.test(
  require('fs').readFileSync(process.argv[1], 'utf8'),
)) {
  console.error('encode helper must not mark ffmpegCommand streams removed');
  process.exit(6);
}
"""
        subprocess.run([node, "-e", script, str(ENCODE)], check=True, text=True)

    def test_attach_script_dry_run_builds_flow(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            radarr = root / "radarr.xml"
            sonarr = root / "sonarr.xml"
            radarr.write_text("<Config><ApiKey>radarr-test-key-32chars-xxxxxx</ApiKey></Config>\n")
            sonarr.write_text("<Config><ApiKey>sonarr-test-key-32chars-xxxxxx</ApiKey></Config>\n")
            proc = subprocess.run(
                [
                    sys.executable,
                    str(ATTACH),
                    "--dry-run",
                    "--flow-json",
                    str(FLOW_JSON),
                    "--classify-js",
                    str(CLASSIFY),
                    "--encode-js",
                    str(ENCODE),
                    "--radarr-config",
                    str(radarr),
                    "--sonarr-config",
                    str(sonarr),
                ],
                check=True,
                text=True,
                capture_output=True,
            )
        self.assertIn("dry-run ok", proc.stdout)
        self.assertNotIn("Require Review", proc.stdout)
        self.assertIn("Replace Original File", proc.stdout)
        self.assertIn("Skip: already a fleet encode", proc.stdout)
        self.assertIn("Refuse:", proc.stdout)
        self.assertIn("av1_qsv is not usable", proc.stdout)

    def test_attach_script_sets_movies_cache_to_temp(self) -> None:
        src = ATTACH.read_text(encoding="utf-8")
        self.assertIn('MOVIES_CACHE = "/temp"', src)
        self.assertIn('"cache": MOVIES_CACHE', src)
        self.assertIn("movies.get(\"cache\") == MOVIES_CACHE", src)

    def test_requeue_transcode_errors_defaults_to_dry_run(self) -> None:
        src = REQUEUE_ERRORS.read_text(encoding="utf-8")
        self.assertIn('DECISION = "Transcode error"', src)
        self.assertIn('TARGET = "Queued"', src)
        self.assertIn("--apply", src)
        self.assertIn("if not args.apply:", src)
        self.assertIn("FileJSONDB", src)
        # bash -n the script via python -m py_compile
        subprocess.run([sys.executable, "-m", "py_compile", str(REQUEUE_ERRORS)], check=True)

    def test_requeue_keeps_the_newest_report(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            older = root / "old()transcode()a.txt"
            newer = root / "new()transcode()b.txt"
            other = root / "other()transcode()c.txt"
            older.write_text(
                'Received file, original: "/movies/A.mkv"\n'
                "Encoder av1_qsv is disabled\n"
                "No next plugin\n"
            )
            newer.write_text(
                'Received file, original: "/movies/A.mkv"\n'
                "fleet ffmpeg -c:v av1_qsv\n"
            )
            other.write_text(
                'Received file, original: "/movies/B.mkv"\n'
                "Encoder av1_qsv is disabled\n"
                "No next plugin\n"
            )
            os.utime(older, (1_700_000_000, 1_700_000_000))
            os.utime(newer, (1_700_000_100, 1_700_000_100))
            proc = subprocess.run(
                [sys.executable, str(REQUEUE), "--reports", str(root)],
                check=True,
                text=True,
                capture_output=True,
            )
        self.assertIn("false skips=1", proc.stdout)
        self.assertIn("/movies/B.mkv", proc.stdout)
        self.assertNotIn("/movies/A.mkv", proc.stdout)


if __name__ == "__main__":
    unittest.main()
