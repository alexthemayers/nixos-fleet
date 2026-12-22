"""Builds Tdarr's flow Fleet media v3 as JSON on stdout (services/tdarr/default.nix).

Each node is a community flow plugin with its inputs, or a Custom JS step whose
code is a file next to this one. The Radarr and Sonarr API keys stay empty here:
the tdarr-flow unit fills them in from their config.xml when it writes the flow.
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
    "fHw": ("checkNodeHardwareEncoder", "1.0.0", "hevc_qsv available?", {"hardwareEncoder": "hevc_qsv"}, 0),
    "fNoGpu": ("failFlow", "1.0.0", "No hevc_qsv", {"reason": "hevc_qsv is not usable on this node"}, 1),
    "fDone": ("checkFlowVariable", "1.0.0", "Already done (FLEET_ENCODE=3)?",
              {"variable": "{{{args.inputFileObj.ffProbeData.format.tags.FLEET_ENCODE}}}", "condition": "==", "value": "3"}, 0),
    "fDoneNote": ("comment", "1.0.0", "Already done", {}, 1),
    "fHasVideo": ("checkStreamsCount", "1.0.0", "Has video?", {"streamType": "video", "streamsTarget": "1"}, 0),
    "fHasAudio": ("checkStreamsCount", "1.0.0", "Has audio?", {"streamType": "audio", "streamsTarget": "1"}, 0),
    "fRes": ("checkVideoResolution", "1.0.0", "Below 720p?", {}, 0),
    "fLeave": ("comment", "1.0.0", "Leave alone (below 720p, no video/audio, nothing to change, HDR it can't carry)", {}, 2),
    "fStart": ("ffmpegCommandStart", "1.0.0", "Begin", {}, 0),
    "fContainer": ("ffmpegCommandSetContainer", "1.0.0", "MKV", {"container": "mkv", "forceConform": "false"}, 0),
    "fCover": ("ffmpegCommandRemoveStreamByProperty", "1.0.0", "Drop cover art",
               {"codecType": "any", "propertyToCheck": "codec_name", "valuesToRemove": "mjpeg,png,bmp", "condition": "includes"}, 0),
    "fData": ("ffmpegCommandRemoveDataStreams", "1.0.0", "Drop data streams", {}, 0),
    "fPlan": ("customFunction", "1.0.0", "Fleet plan: audio, subtitles, video budget", {"code": (here / "plan.js").read_text()}, 0),
    "fArgs": ("ffmpegCommandCustomArguments", "1.0.0", "GPU decode, DRC off, marker",
              {"inputArguments": HW_IN,
               "outputArguments": "-metadata FLEET_ENCODE=3 -metadata FLEET_VIDEO={{{args.variables.user.fleetVideoNote}}}"}, 0),
    "fExec": ("ffmpegCommandExecute", "1.0.0", "Execute", {}, 0),
    "fInject": ("customFunction", "1.0.0", "Re-inject HDR10+ and Dolby Vision", {"code": (here / "inject-hdr.js").read_text()}, 0),
    "fMkv": ("runMkvPropEdit", "1.0.0", "Track statistics", {}, 0),
    "fDuration": ("compareFileDurationRatio", "1.0.0", "Duration within 2%?", {"greaterThan": "98", "lessThan": "102"}, 0),
    "fFailDuration": ("failFlow", "1.0.0", "Duration off", {"reason": "Output duration differs from the original by over 2%"}, 1),
    # VAAPI, as every other decode here: a QSV decode of Inception's remux hung
    # the video engine twice (2026-12-15), failing every other GPU job until
    # killed; VAAPI decoded the same file cleanly each time.
    "fHealth": ("customFunction", "1.0.0", "Thorough health check", {"code": (here / "health-check.js").read_text()}, 0),
    "fBudget": ("checkOverallBitrate", "1.0.0", "Within its budget, +15%?",
                {"unit": "mbps", "greaterThan": "0", "lessThan": "{{{args.variables.user.fleetLimitMbps}}}"}, 0),
    "fFailBudget": ("failFlow", "1.0.0", "Over budget", {"reason": "Output is over its budget +15% (the plan logs it)"}, 1),
    "fAudioCount": ("checkStreamsCount", "1.0.0", "Output has audio?", {"streamType": "audio", "streamsTarget": "1"}, 0),
    "fFailAudio": ("failFlow", "1.0.0", "No audio", {"reason": "Output has no audio"}, 1),
    # 110%: a remux stores mkvmerge's zlib-compressed PGS raw (Sweeney Todd, 40 tracks: +2.1%).
    # An encode can't grow: it targets 95% of a budget the source is over.
    "fSize": ("compareFileSizeRatio", "2.0.0", "Size 1-110% of the original?", {"greaterThan": "1", "lessThan": "110"}, 0),
    "fFailSmall": ("failFlow", "1.0.0", "Suspiciously small", {"reason": "Output is under 1% of the original"}, 1),
    "fFailBig": ("failFlow", "1.0.0", "Bigger", {"reason": "Output is over 110% of the original"}, 2),
    "fPerms": ("setFilePermissions", "1.0.0", "Original's mode",
               {"fileToUpdate": "workingFile", "permissionSource": "originalFile", "customPermissions": "664",
                "ownerGroupSource": "unchanged", "customUser": "", "customGroup": ""}, 0),
    "fReplace": ("replaceOriginalFile", "1.0.0", "Replace in place", {}, 0),
    "fWhichArr": ("checkFlowVariable", "1.0.0", "An episode?",
                  {"variable": "{{{args.variables.user.fleetArr}}}", "condition": "==", "value": "sonarr"}, 0),
    "fSonarr": ("notifyRadarrOrSonarr", "3.0.0", "Tell Sonarr",
                {"arr": "sonarr", "arr_api_key": "", "arr_host": "http://127.0.0.1:8989",
                 "unmonitor_after_refresh": "false"}, 1),
    "fRadarr": ("notifyRadarrOrSonarr", "3.0.0", "Tell Radarr",
                {"arr": "radarr", "arr_api_key": "", "arr_host": "http://127.0.0.1:7878",
                 "unmonitor_after_refresh": "false"}, 0),
}
edges = [
    ("fInput", 1, "fHw"), ("fHw", 1, "fDone"), ("fHw", 2, "fNoGpu"),
    ("fDone", 1, "fDoneNote"), ("fDone", 2, "fHasVideo"),
    ("fHasVideo", 1, "fLeave"), ("fHasVideo", 2, "fHasAudio"), ("fHasVideo", 3, "fHasAudio"),
    ("fHasAudio", 1, "fLeave"), ("fHasAudio", 2, "fRes"), ("fHasAudio", 3, "fRes"),
    *[("fRes", n, "fLeave") for n in (1, 2)], *[("fRes", n, "fStart") for n in range(3, 10)],
    ("fStart", 1, "fContainer"), ("fContainer", 1, "fCover"), ("fCover", 1, "fData"), ("fData", 1, "fPlan"),
    ("fPlan", 1, "fArgs"), ("fPlan", 2, "fLeave"),
    ("fArgs", 1, "fExec"), ("fExec", 1, "fInject"), ("fInject", 1, "fMkv"), ("fMkv", 1, "fDuration"),
    ("fDuration", 1, "fHealth"), ("fDuration", 2, "fFailDuration"), ("fDuration", 3, "fFailDuration"),
    ("fHealth", 1, "fBudget"), ("fBudget", 1, "fAudioCount"), ("fBudget", 2, "fFailBudget"),
    ("fAudioCount", 1, "fFailAudio"), ("fAudioCount", 2, "fSize"), ("fAudioCount", 3, "fSize"),
    ("fSize", 1, "fPerms"), ("fSize", 2, "fFailSmall"), ("fSize", 3, "fFailBig"),
    ("fPerms", 1, "fReplace"), ("fReplace", 1, "fWhichArr"),
    ("fWhichArr", 1, "fSonarr"), ("fWhichArr", 2, "fRadarr"),
]
plugins = []
for row, (nid, (plugin, version, label, inputs, col)) in enumerate(nodes.items()):
    plugins.append({"id": nid, "name": label, "sourceRepo": "Community", "pluginName": plugin, "version": version,
                    "fpEnabled": True, "position": {"x": col * 360, "y": row * 90}, "inputsDB": inputs})
flow = {
    "_id": "fleet-media-3",
    "name": "Fleet media v3",
    "description": "Films and episodes: original-language audio (+ English), AAC where the source isn't AAC/AC3/E-AC3, "
                   "text and PGS subtitles; the video stays unless the file is over its budget, then HEVC on QSV "
                   "with HDR10+ and Dolby Vision re-injected. Docs: docs/services/tdarr.md in nixos-fleet.",
    "tags": "fleet,hevc,qsv",
    "flowPlugins": plugins,
    "flowEdges": [{"id": f"e{i}", "source": s, "sourceHandle": str(h), "target": t, "targetHandle": None}
                  for i, (s, h, t) in enumerate(edges, 1)],
}
missing = {n for e in edges for n in (e[0], e[2])} - set(nodes)
assert not missing, missing
json.dump(flow, sys.stdout)
