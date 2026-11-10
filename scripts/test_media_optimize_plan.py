#!/usr/bin/env python3
"""Decisions for the fleet HEVC encode. No host, no ffmpeg."""

from __future__ import annotations

import io
import json
import sys
import unittest
from pathlib import Path

import media_optimize_plan as plan

ROOT = Path(__file__).resolve().parents[1]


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
        probe = _probe(
            _video(),
            _audio(1, "eac3", 6),
            _audio(2, "aac", 2),
        )
        need, reason = plan.needs_encode(probe, "Remux-2160p")
        self.assertFalse(need)
        self.assertIn("meets", reason)

    def test_pgs_and_high_bitrate_and_wrong_audio_need_encode(self) -> None:
        pgs = _probe(_video(), _audio(1, "aac", 2), {"index": 3, "codec_type": "subtitle", "codec_name": "hdmv_pgs_subtitle"})
        self.assertTrue(plan.needs_encode(pgs)[0])
        hot = _probe(_video(bit_rate="80000000"), _audio(1, "aac", 2), bit_rate="82000000")
        self.assertTrue(plan.needs_encode(hot)[0])
        ac3 = _probe(_video(), _audio(1, "ac3", 6))
        self.assertTrue(plan.needs_encode(ac3)[0])
        stereo_ok = _probe(_video(profile="Main", pix_fmt="yuv420p", color_transfer="bt709", bit_rate="8000000"), _audio(1, "aac", 2), bit_rate="9000000")
        self.assertFalse(plan.needs_encode(stereo_ok)[0])

    def test_output_name_keeps_remux_token(self) -> None:
        self.assertEqual(
            plan.output_name("The Odyssey (2026) Remux-2160p.mkv", 2160),
            "The Odyssey (2026) Remux-2160p FleetHDR.mkv",
        )

    def test_under_cap_hevc_copies_video(self) -> None:
        probe = _probe(
            _video(),
            _audio(1, "truehd", 8),
            {"index": 4, "codec_type": "subtitle", "codec_name": "hdmv_pgs_subtitle"},
            {"index": 5, "codec_type": "subtitle", "codec_name": "subrip"},
        )
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        self.assertEqual(args[args.index("-c:v") + 1], "copy")
        self.assertIn("-map_metadata", args)
        self.assertEqual(args[args.index("-map_metadata") + 1], "-1")
        self.assertNotIn("hevc_qsv", args)
        self.assertIn("eac3", args)
        self.assertIn("aac", args)
        self.assertIn("0:5", args)
        self.assertNotIn("0:4", args)

    def test_over_cap_uses_40_60(self) -> None:
        probe = _probe(
            _video(bit_rate="64000000"),
            _audio(1, "truehd", 8),
        )
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        self.assertIn("hevc_qsv", args)
        self.assertNotIn("-global_quality:v", args)
        self.assertIn("54000000", args)
        self.assertIn("60000000", args)
        self.assertIn("main10", args)

    def test_low_bitrate_h264_is_clamped_to_source(self) -> None:
        probe = _probe(
            _video(codec_name="h264", profile="High", pix_fmt="yuv420p", color_transfer="bt709", bit_rate="8000000"),
            _audio(1, "aac", 2),
        )
        args = plan.ffmpeg_args("/src.mkv", probe, "/out.mkv", None)
        self.assertIn("hevc_qsv", args)
        self.assertIn("7200000", args)
        self.assertIn("8000000", args)
        self.assertNotIn("60000000", args)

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
        output = _probe(_video(), _audio(1, "eac3", 6), _audio(2, "aac", 2))
        output["format"]["duration"] = "10.0"
        ok, reason = plan.verify(source, output, None)
        self.assertFalse(ok)
        self.assertIn("duration", reason)

    def test_image_digest_matches_jellyfin_role(self) -> None:
        defaults = (
            ROOT
            / "collections/ansible_collections/fleet/debian_guest/roles/apps/defaults/main.yml"
        ).read_text()
        script = (ROOT / "scripts/media-optimize-encode.sh").read_text()
        digest = "sha256:fea863d0cd9ec445985d9c75fc6ed64e38a1d2766cf0c250a33d553f4fc1b771"
        self.assertIn(digest, defaults)
        self.assertIn(digest, script)

    def test_decide_cli_exit_codes(self) -> None:
        probe = _probe(_video(), _audio(1, "aac", 2))
        raw = json.dumps(probe)
        from contextlib import redirect_stdout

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
        self.assertIn("main10", args)
        output = _probe(
            _video(
                profile="Main 10",
                pix_fmt="yuv420p10le",
                color_transfer="bt709",
                color_primaries="bt709",
                color_space="bt709",
                bit_rate="20000000",
            ),
            _audio(1, "eac3", 6),
            _audio(2, "aac", 2),
        )
        ok, reason = plan.verify(probe, output, None)
        self.assertTrue(ok, reason)
        washed = _probe(
            _video(bit_rate="20000000"),
            _audio(1, "eac3", 6),
            _audio(2, "aac", 2),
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
        self.assertIn("main10", args)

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
        probe = _probe(video, _audio(1, "eac3", 6), _audio(2, "aac", 2))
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


if __name__ == "__main__":
    unittest.main()
