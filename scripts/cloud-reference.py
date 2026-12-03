#!/usr/bin/env python3
"""Create cloud reference transcripts for BENCHMARKING ONLY (run on a Mac, never in the app).

Uploads an audio file to AssemblyAI and/or Deepgram and saves the JSON next to it as
<name>.assemblyai.json / <name>.deepgram.json. scripts/device-selftest.sh pushes those files with the clip,
and the on-device self-test scores Incarnate's local transcript, speakers and findings against them.

Only use recordings whose participants agreed to this upload. The app itself never sends audio anywhere.

  ASSEMBLYAI_API_KEY=... DEEPGRAM_API_KEY=... python3 scripts/cloud-reference.py --consent meeting.wav
  python3 scripts/cloud-reference.py --consent --service deepgram .local/AudioFixtures/three-rare.wav

Requests (English, speaker labels, fillers kept so filler recall can be scored):
  AssemblyAI  POST /v2/upload, POST /v2/transcript {speaker_labels, disfluencies}, poll GET /v2/transcript/{id}
  Deepgram    POST /v1/listen?model=nova-3&diarize=true&punctuate=true&utterances=true&filler_words=true
Not exercised in CI; check the services' current API documentation if a request is rejected.
"""
import argparse
import json
import os
from pathlib import Path
import sys
import time
import urllib.request


def request(url, data=None, headers=None, method=None):
    req = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    with urllib.request.urlopen(req, timeout=600) as response:
        return json.loads(response.read())


def assemblyai(path, key):
    headers = {"authorization": key}
    upload = request("https://api.assemblyai.com/v2/upload", data=path.read_bytes(),
                     headers={**headers, "content-type": "application/octet-stream"}, method="POST")
    body = json.dumps({"audio_url": upload["upload_url"], "speaker_labels": True, "language_code": "en",
                       "disfluencies": True, "punctuate": True, "format_text": True}).encode()
    job = request("https://api.assemblyai.com/v2/transcript", data=body,
                  headers={**headers, "content-type": "application/json"}, method="POST")
    while True:
        result = request(f"https://api.assemblyai.com/v2/transcript/{job['id']}", headers=headers)
        if result["status"] == "completed":
            return result
        if result["status"] == "error":
            raise RuntimeError(result.get("error", "AssemblyAI error"))
        time.sleep(3)


def deepgram(path, key):
    query = "model=nova-3&language=en&diarize=true&punctuate=true&utterances=true&filler_words=true&smart_format=true"
    content = "audio/wav" if path.suffix.lower() == ".wav" else "audio/mp4"
    return request(f"https://api.deepgram.com/v1/listen?{query}", data=path.read_bytes(),
                   headers={"Authorization": f"Token {key}", "Content-Type": content}, method="POST")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("audio", nargs="+", type=Path)
    parser.add_argument("--service", choices=["assemblyai", "deepgram", "both"], default="both")
    parser.add_argument("--consent", action="store_true",
                        help="confirm every participant agreed to sending this audio to the cloud service")
    args = parser.parse_args()
    if not args.consent:
        sys.exit("Refusing to upload without --consent (participants must agree to cloud processing).")
    services = ["assemblyai", "deepgram"] if args.service == "both" else [args.service]
    for path in args.audio:
        for service in services:
            key = os.environ.get("ASSEMBLYAI_API_KEY" if service == "assemblyai" else "DEEPGRAM_API_KEY")
            if not key:
                print(f"skip {service}: set {'ASSEMBLYAI_API_KEY' if service == 'assemblyai' else 'DEEPGRAM_API_KEY'}")
                continue
            started = time.time()
            result = assemblyai(path, key) if service == "assemblyai" else deepgram(path, key)
            out = path.with_suffix(f".{service}.json")
            out.write_text(json.dumps(result, indent=1))
            print(f"{path.name}: {service} reference -> {out} ({time.time() - started:.1f} s)")


if __name__ == "__main__":
    main()
