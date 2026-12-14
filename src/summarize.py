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

"""Unit tests for the summarize Lambda. S3 and Bedrock are mocked, so nothing touches AWS."""
import io
import json
import os
import unittest
from unittest.mock import patch

from botocore.exceptions import ClientError

from src.summarize import lambda_handler, summarize, transcript_text

TEXT_BUCKET = "lesson5-text"
KEY = "transcripts/job-1-transcript.json"

WITH_SPEAKERS = {
    "results": {
        "transcripts": [{"transcript": "hello there hi"}],
        "speaker_labels": {"segments": [
            {"speaker_label": "spk_0", "items": [{"start_time": "0.0"}, {"start_time": "0.5"}]},
            {"speaker_label": "spk_1", "items": [{"start_time": "1.0"}]},
        ]},
        "items": [
            {"type": "pronunciation", "start_time": "0.0", "alternatives": [{"content": "hello"}]},
            {"type": "pronunciation", "start_time": "0.5", "alternatives": [{"content": "there"}]},
            {"type": "punctuation", "alternatives": [{"content": "."}]},
            {"type": "pronunciation", "start_time": "1.0", "alternatives": [{"content": "hi"}]},
        ],
    }
}

WITHOUT_SPEAKERS = {"results": {"transcripts": [{"transcript": "just one voice"}], "items": []}}


def record(key=KEY, bucket=TEXT_BUCKET, event="ObjectCreated:Put"):
    return {"eventName": event, "s3": {"bucket": {"name": bucket}, "object": {"key": key}}}


def bedrock_reply(text="SUMMARY"):
    return {"output": {"message": {"content": [{"text": text}]}}}


class TranscriptTextTests(unittest.TestCase):
    def test_speaker_labels_become_lines(self):
        self.assertEqual(transcript_text(WITH_SPEAKERS), "spk_0: hello there\nspk_1: hi")

    def test_plain_transcript_without_speakers(self):
        self.assertEqual(transcript_text(WITHOUT_SPEAKERS), "just one voice")

    def test_empty_segments_fall_back_to_plain_transcript(self):
        body = {"results": {"transcripts": [{"transcript": "fallback"}],
                            "speaker_labels": {"segments": []}, "items": []}}
        self.assertEqual(transcript_text(body), "fallback")

    def test_segments_with_no_matching_words_are_skipped(self):
        body = json.loads(json.dumps(WITH_SPEAKERS))
        body["results"]["speaker_labels"]["segments"].append(
            {"speaker_label": "spk_2", "items": [{"start_time": "9.9"}]})
        self.assertEqual(transcript_text(body), "spk_0: hello there\nspk_1: hi")


class SummarizeTests(unittest.TestCase):
    def test_prompt_and_model(self):
        with patch("src.summarize.bedrock") as bedrock:
            bedrock.converse.return_value = bedrock_reply("OK")
            self.assertEqual(summarize("some talk", "model-x"), "OK")
        kwargs = bedrock.converse.call_args.kwargs
        self.assertEqual(kwargs["modelId"], "model-x")
        prompt = kwargs["messages"][0]["content"][0]["text"]
        self.assertIn("Summarize", prompt)
        self.assertTrue(prompt.endswith("some talk"))


class HandlerTests(unittest.TestCase):
    def setUp(self):
        env = patch.dict(os.environ, {"BEDROCK_MODEL_ID": "test-model"})
        env.start()
        self.addCleanup(env.stop)
        self.s3 = patch("src.summarize.s3").start()
        self.bedrock = patch("src.summarize.bedrock").start()
        self.log = patch("src.summarize.log").start()
        self.addCleanup(patch.stopall)
        body = json.dumps(WITH_SPEAKERS).encode()
        self.s3.get_object.side_effect = lambda **kwargs: {"Body": io.BytesIO(body)}
        self.bedrock.converse.return_value = bedrock_reply()

    def puts(self):
        return {c.kwargs["Key"]: c.kwargs for c in self.s3.put_object.call_args_list}

    def test_writes_results_and_per_job_summary(self):
        written = lambda_handler({"Records": [record()]}, None)
        self.assertEqual(written, ["results.txt", "summaries/job-1.txt"])
        puts = self.puts()
        self.assertEqual(set(puts), {"results.txt", "summaries/job-1.txt"})
        for kwargs in puts.values():
            self.assertEqual(kwargs["Bucket"], TEXT_BUCKET)
            self.assertEqual(kwargs["Body"], b"SUMMARY")
            self.assertEqual(kwargs["ContentType"], "text/plain")
        self.log.assert_called_once_with("summary_written", source=KEY, outputs=written)

    def test_reads_the_transcript_and_sends_speaker_text_to_the_model(self):
        lambda_handler({"Records": [record()]}, None)
        self.s3.get_object.assert_called_once_with(Bucket=TEXT_BUCKET, Key=KEY)
        kwargs = self.bedrock.converse.call_args.kwargs
        self.assertEqual(kwargs["modelId"], "test-model")
        self.assertIn("spk_0: hello there\nspk_1: hi",
                      kwargs["messages"][0]["content"][0]["text"])

    def test_url_encoded_keys_are_decoded(self):
        lambda_handler({"Records": [record("transcripts/my+job-transcript.json")]}, None)
        self.s3.get_object.assert_called_once_with(
            Bucket=TEXT_BUCKET, Key="transcripts/my job-transcript.json")
        self.assertIn("summaries/my job.txt", self.puts())

    def test_other_keys_are_ignored(self):
        for key in ("results.txt",
                    "summaries/job-1.txt",
                    "transcripts/.write_access_check_file.temp",
                    "transcripts/job-1.json",
                    "other/job-1-transcript.json",
                    "incoming/dialog.mp3"):
            with self.subTest(key=key):
                self.assertEqual(lambda_handler({"Records": [record(key)]}, None), [])
        self.s3.get_object.assert_not_called()
        self.bedrock.converse.assert_not_called()
        self.s3.put_object.assert_not_called()

    def test_non_create_events_are_ignored(self):
        event = {"Records": [record(event="ObjectRemoved:Delete")]}
        self.assertEqual(lambda_handler(event, None), [])
        self.s3.get_object.assert_not_called()

    def test_empty_events(self):
        self.assertEqual(lambda_handler({}, None), [])
        self.assertEqual(lambda_handler({"Records": []}, None), [])
        self.bedrock.converse.assert_not_called()

    def test_batch_handles_every_record(self):
        records = [record(), record("transcripts/job-2-transcript.json")]
        lambda_handler({"Records": records}, None)
        self.assertEqual(self.bedrock.converse.call_count, 2)
        self.assertEqual(set(self.puts()),
                         {"results.txt", "summaries/job-1.txt", "summaries/job-2.txt"})

    def test_model_id_is_required(self):
        with patch.dict(os.environ, {}, clear=True):
            with self.assertRaises(KeyError):
                lambda_handler({"Records": [record()]}, None)

    def test_bedrock_failure_propagates_and_writes_nothing(self):
        self.bedrock.converse.side_effect = ClientError(
            {"Error": {"Code": "AccessDeniedException"}}, "Converse")
        with self.assertRaises(ClientError):
            lambda_handler({"Records": [record()]}, None)
        self.s3.put_object.assert_not_called()


if __name__ == "__main__":
    unittest.main()    