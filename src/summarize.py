"""Summarize a Transcribe transcript with Amazon Bedrock and write the result to S3."""
import json
import os
import urllib.parse

import boto3

s3 = boto3.client("s3")
bedrock = boto3.client("bedrock-runtime", region_name=os.environ.get("AWS_REGION", "us-west-2"))


def log(event, **fields):
    print(json.dumps({"event": event, **fields}))


def transcript_text(body):
    """Return 'speaker_N: text' lines from a Transcribe JSON document."""
    results = body["results"]
    segments = results.get("speaker_labels", {}).get("segments", [])
    if not segments:
        return results["transcripts"][0]["transcript"]
    words = {w["start_time"]: w["alternatives"][0]["content"]
             for w in results["items"] if w["type"] == "pronunciation"}
    lines = []
    for seg in segments:
        spoken = " ".join(words.get(i["start_time"], "") for i in seg["items"]).strip()
        if spoken:
            lines.append(f"{seg['speaker_label']}: {spoken}")
    return "\n".join(lines)


def summarize(text, model_id):
    prompt = ("Summarize the following conversation. Give a short overview, then "
              "bullet points for key topics and any action items.\n\n" + text)
    response = bedrock.converse(
        modelId=model_id,
        messages=[{"role": "user", "content": [{"text": prompt}]}],
        inferenceConfig={"maxTokens": 1000, "temperature": 0.2},
    )
    return response["output"]["message"]["content"][0]["text"]


def lambda_handler(event, context):
    model_id = os.environ["BEDROCK_MODEL_ID"]
    written = []
    for record in event.get("Records", []):
        if not record["eventName"].startswith("ObjectCreated"):
            continue
        bucket = record["s3"]["bucket"]["name"]
        key = urllib.parse.unquote_plus(record["s3"]["object"]["key"])
        if not (key.startswith("transcripts/") and key.endswith("-transcript.json")):
            continue
        body = json.loads(s3.get_object(Bucket=bucket, Key=key)["Body"].read())
        summary = summarize(transcript_text(body), model_id).encode("utf-8")
        name = key.removeprefix("transcripts/").removesuffix("-transcript.json")
        for out_key in ("results.txt", f"summaries/{name}.txt"):
            s3.put_object(Bucket=bucket, Key=out_key, Body=summary, ContentType="text/plain")
            written.append(out_key)
        log("summary_written", source=key, outputs=written)
    return written