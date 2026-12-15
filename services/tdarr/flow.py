"""Builds Tdarr's flow Fleet AV1 v2 as JSON on stdout (services/tdarr/default.nix).

Each node is a community flow plugin with its inputs, or a Custom JS step whose
code is a file next to this one. fRadarr's API key stays empty here: the
tdarr-flow unit fills it in from Radarr's config.xml when it writes the flow.
"""
import json
import sys
from pathlib import Path

here = Path(__file__).parent

HW_IN = ("-init_hw_device vaapi=va:/dev/dri/renderD128,driver=iHD -init_hw_device qsv=qs@va "
         "-filter_hw_device qs -hwaccel vaapi -hwaccel_output_format vaapi -drc_scale 0")

# id: (plugin, version, label, inputs, column)
nodes = {
    "fInput": ("inputFile", "1.0.0", "Input", {"fileAccessChecks": "false", "pauseNodeIfAccessChecksFail": "false"}, 0),
    "fHw": ("checkNodeHardwareEncoder", "1.0.0", "av1_qsv available?", {"hardwareEncoder": "av1_qsv"}, 0),
    "fNoGpu": ("failFlow", "1.0.0", "No av1_qsv", {"reason": "av1_qsv is not usable on this node"}, 1),
    "fDone": ("checkFlowVariable", "1.0.0", "Already encoded (FLEET_ENCODE=2)?",
              {"variable": "{{{args.inputFileObj.ffProbeData.format.tags.FLEET_ENCODE}}}", "condition": "==", "value": "2"}, 0),
    "fDoneNote": ("comment", "1.0.0", "Already done", {}, 1),
    "fHasVideo": ("checkStreamsCount", "1.0.0", "Has video?", {"streamType": "video", "streamsTarget": "1"}, 0),
    "fHasAudio": ("checkStreamsCount", "1.0.0", "Has audio?", {"streamType": "audio", "streamsTarget": "1"}, 0),
    "fRes": ("checkVideoResolution", "1.0.0", "Below 720p?", {}, 0),
    "fAv1": ("checkVideoCodec", "1.0.0", "Already AV1?", {"codec": "av1"}, 0),
    "fAv1Rate": ("checkVideoBitrate", "1.0.0", "AV1 at most 40 Mbps?", {"unit": "mbps", "greaterThan": "0", "lessThan": "40"}, 1),
    "fCopyVar": ("setFlowVariable", "1.0.0", "Keep the video", {"variable": "fleetVideoArgs", "value": " "}, 1),
    "fCopyNote": ("setFlowVariable", "1.0.0", "Note: source AV1", {"variable": "fleetVideoNote", "value": "source-av1"}, 1),
    "fPlan": ("customFunction", "1.0.0", "Fleet video plan", {"code": (here / "video-plan.js").read_text()}, 0),
    "fLeave": ("comment", "1.0.0", "Leave alone (below 720p, no video/audio, DV profile 5)", {}, 2),
    "fStartEnc": ("ffmpegCommandStart", "1.0.0", "Begin (encode)", {}, 0),
    "fContainerEnc": ("ffmpegCommandSetContainer", "1.0.0", "MKV", {"container": "mkv", "forceConform": "false"}, 0),
    "fEncoder": ("ffmpegCommandSetVideoEncoder", "1.0.0", "AV1 on QSV (args from the plan)",
                 {"outputCodec": "av1", "ffmpegPresetEnabled": "false", "ffmpegQualityEnabled": "false",
                  "hardwareEncoding": "true", "hardwareType": "qsv", "hardwareDecoding": "false", "forceEncoding": "true"}, 0),
    "fStartCopy": ("ffmpegCommandStart", "1.0.0", "Begin (keep video)", {}, 1),
    "fContainerCopy": ("ffmpegCommandSetContainer", "1.0.0", "MKV", {"container": "mkv", "forceConform": "false"}, 1),
    "fSubs": ("ffmpegCommandRemoveStreamByProperty", "1.0.0", "Drop image subtitles",
              {"codecType": "subtitle", "propertyToCheck": "codec_name",
               "valuesToRemove": "hdmv_pgs_subtitle,dvd_subtitle,dvb_subtitle", "condition": "includes"}, 0),
    "fCover": ("ffmpegCommandRemoveStreamByProperty", "1.0.0", "Drop cover art",
               {"codecType": "any", "propertyToCheck": "codec_name", "valuesToRemove": "mjpeg,png,bmp", "condition": "includes"}, 0),
    "fData": ("ffmpegCommandRemoveDataStreams", "1.0.0", "Drop data streams", {}, 0),
    "fAudioPlan": ("customFunction", "1.0.0", "Fleet audio + subtitles", {"code": (here / "audio-plan.js").read_text()}, 0),
    "fOrder": ("ffmpegCommandRorderStreams", "1.0.0", "Order: video, audio by channels, subtitles",
               {"processOrder": "channels,streamTypes", "languages": "", "channels": "7.1,5.1,2,1", "codecs": "",
                "streamTypes": "video,audio,subtitle"}, 0),
    "fArgs": ("ffmpegCommandCustomArguments", "1.0.0", "QSV pipeline, DRC off, video args, marker",
              {"inputArguments": HW_IN,
               "outputArguments": "{{{args.variables.user.fleetVideoArgs}}} -metadata FLEET_ENCODE=2 "
                                  "-metadata FLEET_VIDEO={{{args.variables.user.fleetVideoNote}}}"}, 0),
    "fExec": ("ffmpegCommandExecute", "1.0.0", "Execute", {}, 0),
    "fMkv": ("runMkvPropEdit", "1.0.0", "Track statistics", {}, 0),
    "fDuration": ("compareFileDurationRatio", "1.0.0", "Duration within 2%?", {"greaterThan": "98", "lessThan": "102"}, 0),
    "fFailDuration": ("failFlow", "1.0.0", "Duration off", {"reason": "Output duration differs from the original by over 2%"}, 1),
    # VAAPI, as every other decode here: a QSV decode of Inception's remux hung
    # the video engine twice (2026-12-15), failing every other GPU job until
    # killed; VAAPI decoded the same file cleanly each time.
    "fHealth": ("runHealthCheck", "1.0.0", "Thorough health check", {"type": "thorough", "gpuAcceleration": "vaapi"}, 0),
    "fRate": ("checkOverallBitrate", "1.0.0", "At most 41 Mbps overall?", {"unit": "mbps", "greaterThan": "0", "lessThan": "41"}, 0),
    "fCapTried": ("checkFlowVariable", "1.0.0", "Already re-encoded at the cap?",
                  {"variable": "{{{args.variables.user.fleetCapped}}}", "condition": "==", "value": "1"}, 1),
    "fFailRate": ("failFlow", "1.0.0", "Over the cap", {"reason": "Output is over 40 Mbps even at the capped bitrate"}, 2),
    "fCapped": ("setFlowVariable", "1.0.0", "Mark capped", {"variable": "fleetCapped", "value": "1"}, 1),
    "fCapArgs": ("setFlowVariable", "1.0.0", "Video args: 38/40 Mbps VBR",
                 {"variable": "fleetVideoArgs", "value": "{{{args.variables.user.fleetCapArgs}}}"}, 1),
    "fCapNote": ("setFlowVariable", "1.0.0", "Note: AV1 at the cap", {"variable": "fleetVideoNote", "value": "av1-cap"}, 1),
    "fCapReset": ("setWorkingFile", "1.0.0", "Start again from the original", {"source": "originalFile", "customPath": ""}, 1),
    "fAudioCount": ("checkStreamsCount", "1.0.0", "Output has audio?", {"streamType": "audio", "streamsTarget": "1"}, 0),
    "fFailAudio": ("failFlow", "1.0.0", "No audio", {"reason": "Output has no audio"}, 1),
    "fSize": ("compareFileSizeRatio", "2.0.0", "Smaller than the original?", {"greaterThan": "1", "lessThan": "100"}, 0),
    "fFailSize": ("failFlow", "1.0.0", "Suspiciously small", {"reason": "Output is under 1% of the original"}, 1),
    "fKeep": ("setWorkingFile", "1.0.0", "Not smaller: keep the original", {"source": "originalFile", "customPath": ""}, 2),
    "fPerms": ("setFilePermissions", "1.0.0", "Original's mode",
               {"fileToUpdate": "workingFile", "permissionSource": "originalFile", "customPermissions": "664",
                "ownerGroupSource": "unchanged", "customUser": "", "customGroup": ""}, 0),
    "fReplace": ("replaceOriginalFile", "1.0.0", "Replace in place", {}, 0),
    "fRadarr": ("notifyRadarrOrSonarr", "3.0.0", "Tell Radarr",
                {"arr": "radarr", "arr_api_key": "", "arr_host": "http://127.0.0.1:7878",
                 "unmonitor_after_refresh": "false"}, 0),
}
edges = [
    ("fInput", 1, "fHw"), ("fHw", 1, "fDone"), ("fHw", 2, "fNoGpu"),
    ("fDone", 1, "fDoneNote"), ("fDone", 2, "fHasVideo"),
    ("fHasVideo", 1, "fLeave"), ("fHasVideo", 2, "fHasAudio"), ("fHasVideo", 3, "fHasAudio"),
    ("fHasAudio", 1, "fLeave"), ("fHasAudio", 2, "fRes"), ("fHasAudio", 3, "fRes"),
    *[("fRes", n, "fLeave") for n in (1, 2)], *[("fRes", n, "fAv1") for n in range(3, 10)],
    ("fAv1", 1, "fAv1Rate"), ("fAv1", 2, "fPlan"),
    ("fAv1Rate", 1, "fCopyVar"), ("fAv1Rate", 2, "fPlan"), ("fCopyVar", 1, "fCopyNote"), ("fCopyNote", 1, "fStartCopy"),
    ("fPlan", 1, "fStartEnc"), ("fPlan", 2, "fStartCopy"), ("fPlan", 3, "fLeave"),
    ("fStartEnc", 1, "fContainerEnc"), ("fContainerEnc", 1, "fEncoder"), ("fEncoder", 1, "fSubs"),
    ("fStartCopy", 1, "fContainerCopy"), ("fContainerCopy", 1, "fSubs"),
    ("fSubs", 1, "fCover"), ("fCover", 1, "fData"), ("fData", 1, "fAudioPlan"), ("fAudioPlan", 1, "fOrder"),
    ("fOrder", 1, "fArgs"), ("fArgs", 1, "fExec"), ("fExec", 1, "fMkv"), ("fMkv", 1, "fDuration"),
    ("fDuration", 1, "fHealth"), ("fDuration", 2, "fFailDuration"), ("fDuration", 3, "fFailDuration"),
    ("fHealth", 1, "fRate"), ("fRate", 1, "fAudioCount"), ("fRate", 2, "fCapTried"),
    ("fCapTried", 1, "fFailRate"), ("fCapTried", 2, "fCapped"), ("fCapped", 1, "fCapArgs"),
    ("fCapArgs", 1, "fCapNote"), ("fCapNote", 1, "fCapReset"), ("fCapReset", 1, "fStartEnc"),
    ("fAudioCount", 1, "fFailAudio"), ("fAudioCount", 2, "fSize"), ("fAudioCount", 3, "fSize"),
    ("fSize", 1, "fPerms"), ("fSize", 2, "fFailSize"), ("fSize", 3, "fKeep"),
    ("fPerms", 1, "fReplace"), ("fReplace", 1, "fRadarr"),
]
plugins = []
for row, (nid, (plugin, version, label, inputs, col)) in enumerate(nodes.items()):
    plugins.append({"id": nid, "name": label, "sourceRepo": "Community", "pluginName": plugin, "version": version,
                    "fpEnabled": True, "position": {"x": col * 360, "y": row * 90}, "inputsDB": inputs})
flow = {
    "_id": "fleet-av1-2",
    "name": "Fleet AV1 v2",
    "description": "Movies: AV1 (av1_qsv ICQ, level from a VMAF sample search) or the source video, Opus audio. "
                   "Docs: docs/services/tdarr.md in nixos-fleet.",
    "tags": "fleet,av1,qsv",
    "flowPlugins": plugins,
    "flowEdges": [{"id": f"e{i}", "source": s, "sourceHandle": str(h), "target": t, "targetHandle": None}
                  for i, (s, h, t) in enumerate(edges, 1)],
}
missing = {n for e in edges for n in (e[0], e[2])} - set(nodes)
assert not missing, missing
json.dump(flow, sys.stdout)
