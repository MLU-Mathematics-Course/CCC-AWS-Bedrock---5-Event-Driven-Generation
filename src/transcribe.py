
"""Start a Transcribe job for each incoming MP3."""
import json
import os
import uuid
from urllib.parse import unquote_plus

import boto3
from botocore.exceptions import ClientError


def job_name(bucket, key, etag):
    identity = f"s3://{bucket}/{key}#{etag}"
    return "transcription-job-" + str(uuid.uuid5(uuid.NAMESPACE_URL, identity))


def lambda_handler(event, context):
    jobs = []
    client = None
    for record in event.get("Records", []):
        if not record.get("eventName", "ObjectCreated:Put").startswith("ObjectCreated:"):
            continue
        source = record["s3"]
        bucket = source["bucket"]["name"]
        obj = source["object"]
        key = unquote_plus(obj["key"])
        if not (key.startswith("incoming/") and key.endswith(".mp3")):
            continue
        if bucket != (os.getenv("AUDIO_BUCKET") or os.environ["INPUT_BUCKET"]):
            continue
        output = (os.getenv("S3BUCKETNAMETEXT") or os.getenv("TEXT_BUCKET")
                  or os.environ["OUTPUT_BUCKET"])
        job = job_name(bucket, key, obj["eTag"].strip('"'))
        if client is None:
            client = boto3.client("transcribe")
        try:
            client.start_transcription_job(
                TranscriptionJobName=job,
                LanguageCode="en-US",
                MediaFormat="mp3",
                Media={"MediaFileUri": f"s3://{bucket}/{key}"},
                OutputBucketName=output,
                OutputKey=f"transcripts/{job}-transcript.json",
                Settings={"ShowSpeakerLabels": True, "MaxSpeakerLabels": 2},
            )
        except ClientError as error:
            if error.response["Error"]["Code"] != "ConflictException":
                raise
            print(json.dumps({"event": "existing_job", "job": job}))
            continue
        jobs.append(job)
        print(json.dumps({"event": "transcription_started", "job": job}))
    return jobs
