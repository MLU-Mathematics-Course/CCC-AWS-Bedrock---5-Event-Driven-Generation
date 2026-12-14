#!/usr/bin/env bash
# Run from the repository root with .venv active.
# bash scripts/stage.sh check | upload | verify  [--bucket NAME] [--region REGION]
set -euo pipefail
python - "$@" <<'PY'
"""Stage the course MP3 in S3. Only the upload command writes to AWS."""
import argparse
import base64
import hashlib
import os
from pathlib import Path
import re
import subprocess

import boto3
from botocore.exceptions import BotoCoreError, ClientError

KEY = "staging/dialog.mp3"


def settings():
    # Load project settings only. Credentials come from the active SDK session.
    fields = ("AWS_REGION", "AWS_DEFAULT_REGION", "INPUT_BUCKET", "AUDIO_BUCKET",
              "OUTPUT_BUCKET", "TEXT_BUCKET", "STACK", "STACK_NAME", "LAB_ACCOUNT")
    config = {}
    if Path(".env").is_file():
        for raw in Path(".env").read_text().splitlines():
            field, sep, val = raw.strip().removeprefix("export ").partition("=")
            field = field.strip()
            if sep and field in fields:
                config[field] = val.partition("#")[0].strip().strip("\"'")
    for name in fields:
        if not config.get(name) and os.getenv(name):
            config[name] = os.environ[name]
    return config


def get_destination(cfg, session, region):
    buckets = {cfg.get(name) for name in ("AUDIO_BUCKET", "INPUT_BUCKET")} - {"", None}
    if len(buckets) > 1:
        raise SystemExit("INPUT_BUCKET and AUDIO_BUCKET differ. Confirm the audio bucket in .env.")
    if buckets:
        bucket = buckets.pop()
    else:
        stack = cfg.get("STACK") or cfg.get("STACK_NAME")
        if not stack:
            raise SystemExit("No input bucket set. Check Step 5 and set INPUT_BUCKET in the private .env.")
        cf = session.client("cloudformation", region_name=region)
        data = cf.describe_stacks(StackName=stack)["Stacks"][0]
        if data["StackStatus"] not in ("CREATE_COMPLETE", "UPDATE_COMPLETE", "UPDATE_ROLLBACK_COMPLETE"):
            raise SystemExit("Check CloudFormation stack status: " + data["StackStatus"])
        outputs = {item["OutputKey"]: item["OutputValue"] for item in data.get("Outputs", [])}
        bucket = outputs.get("AudioBucket") or outputs.get("InputBucket") or ""
    if not re.fullmatch(r"[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]", bucket):
        raise SystemExit("Set INPUT_BUCKET to the existing bucket name, with no s3:// or path.")
    if bucket in (cfg.get("OUTPUT_BUCKET"), cfg.get("TEXT_BUCKET")):
        raise SystemExit("The input and output buckets must be distinct for this project.")
    return bucket


def stage():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["check", "upload", "verify"])
    parser.add_argument("--bucket", help="Existing audio bucket name, overriding the input setting")
    parser.add_argument("--region", help="Confirmed deployment region, overriding the local setting")
    args = parser.parse_args()
    source = Path("data/dialog copy.mp3")
    if not source.is_file():
        source = Path("data/dialog.mp3")
    if not source.is_file() or not source.stat().st_size:
        raise SystemExit('Upload "dialog copy.mp3" to the project data/ folder in Studio.')
    if subprocess.run(["git", "check-ignore", "-q", "--", str(source)]).returncode:
        raise SystemExit("Stop. The MP3 must be untracked and ignored by Git.")
    audio = source.read_bytes()
    digest = hashlib.sha256(audio).digest()
    print(f"Local file   {source} ({len(audio):,} bytes)")
    print(f"SHA-256      {digest.hex()}")
    cfg = settings()
    if args.bucket:
        cfg.pop("INPUT_BUCKET", None)
        cfg["AUDIO_BUCKET"] = args.bucket
    session = boto3.Session()
    region = args.region or cfg.get("AWS_REGION") or cfg.get("AWS_DEFAULT_REGION") or session.region_name
    if not region:
        if cfg.get("AUDIO_BUCKET") or cfg.get("INPUT_BUCKET"):
            region = "us-east-1"  # Initial lookup only. S3 returns the actual region below.
        else:
            raise SystemExit("Specify --region and --bucket using the deployed Step 5 values.")
    owner = session.client("sts", region_name=region).get_caller_identity()["Account"]
    if cfg.get("LAB_ACCOUNT") and cfg["LAB_ACCOUNT"] != owner:
        raise SystemExit("AWS account differs from LAB_ACCOUNT. Check your Studio role.")
    bucket = get_destination(cfg, session, region)
    s3 = session.client("s3", region_name=region)
    head = s3.head_bucket(Bucket=bucket, ExpectedBucketOwner=owner)
    actual = head.get("BucketRegion") or head.get("ResponseMetadata", {}).get(
        "HTTPHeaders", {}).get("x-amz-bucket-region")
    if not actual:
        actual = s3.get_bucket_location(Bucket=bucket, ExpectedBucketOwner=owner)["LocationConstraint"]
        actual = {"EU": "eu-west-1", None: "us-east-1"}.get(actual, actual)
    print(f"Destination  s3://{bucket}/{KEY}")
    print(f"Region       {actual}")
    if actual != region:
        raise SystemExit(f"Configured region is {region}. Confirm the bucket and pass --region {actual}.")
    if args.action == "check":
        print("PASS: local audio and bucket access checked. No upload performed.")
        return
    params = dict(Bucket=bucket, Key=KEY, ExpectedBucketOwner=owner)
    if args.action == "upload":
        try:
            s3.put_object(**params, Body=audio, ContentType="audio/mpeg", IfNoneMatch="*",
                          ChecksumSHA256=base64.b64encode(digest).decode())
            print("S3 accepted the upload.")
        except ClientError as exc:
            if exc.response["Error"]["Code"] not in ("PreconditionFailed", "412"):
                raise
            print("The object already exists. Checking its contents without overwriting it.")
    obj = s3.get_object(**params)
    try:
        if obj["ContentLength"] != len(audio) or obj["Body"].read() != audio:
            raise SystemExit("FAIL: the object has different contents. Inspect the existing object.")
    finally:
        obj["Body"].close()
    print(f"PASS: S3 matches the local MP3 byte for byte ({len(audio):,} bytes).")


try:
    stage()
except ClientError as exc:
    err = exc.response["Error"]
    raise SystemExit(f"{exc.operation_name} failed: {err['Code']} - {err.get('Message', '')}")
except BotoCoreError as exc:
    raise SystemExit(str(exc))
PY
