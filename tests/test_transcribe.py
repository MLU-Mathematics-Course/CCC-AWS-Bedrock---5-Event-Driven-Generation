import os
import unittest
from unittest.mock import patch

from botocore.exceptions import ClientError
from src.transcribe import job_name, lambda_handler


def record(key="incoming%2Fdialog.mp3", bucket="lab-audio", event="ObjectCreated:Put"):
    return {"eventName": event, "s3": {
        "bucket": {"name": bucket}, "object": {"key": key, "eTag": "abc"}
    }}


@patch.dict(os.environ, AUDIO_BUCKET="lab-audio", S3BUCKETNAMETEXT="lab-text")
@patch("boto3.client")
class TranscribeTests(unittest.TestCase):
    def test_request(self, client):
        jobs = lambda_handler({"Records": [record()]}, None)
        job = job_name("lab-audio", "incoming/dialog.mp3", "abc")
        self.assertEqual(jobs, [job])
        client.assert_called_once_with("transcribe")
        client.return_value.start_transcription_job.assert_called_once_with(
            TranscriptionJobName=job, LanguageCode="en-US", MediaFormat="mp3",
            Media={"MediaFileUri": "s3://lab-audio/incoming/dialog.mp3"},
            OutputBucketName="lab-text", OutputKey=f"transcripts/{job}-transcript.json",
            Settings={"ShowSpeakerLabels": True, "MaxSpeakerLabels": 2},
        )

    def test_filters(self, client):
        records = [record("staging/dialog.mp3"), record("incoming/file.wav"),
                   record(bucket="other"), record(event="ObjectRemoved:Delete")]
        self.assertEqual(lambda_handler({"Records": records}, None), [])
        client.assert_not_called()

    def test_batch(self, client):
        records = [record(), record("incoming/b.mp3", event="ObjectCreated:Copy")]
        self.assertEqual(len(set(lambda_handler({"Records": records}, None))), 2)

    def test_repeat(self, client):
        start = client.return_value.start_transcription_job
        start.side_effect = ClientError({"Error": {"Code": "ConflictException"}},
                                        "StartTranscriptionJob")
        self.assertEqual(lambda_handler({"Records": [record()]}, None), [])

    def test_denied(self, client):
        start = client.return_value.start_transcription_job
        start.side_effect = ClientError({"Error": {"Code": "AccessDeniedException"}},
                                        "StartTranscriptionJob")
        with self.assertRaises(ClientError):
            lambda_handler({"Records": [record()]}, None)

    def test_empty_event(self, client):
        self.assertEqual(
            lambda_handler({"Records": []}, None),
            []
        )
        client.assert_not_called()

    def test_alternate_bucket_names(self, client):
        env = {
            "INPUT_BUCKET": "lab-audio",
            "OUTPUT_BUCKET": "other-text"
        }

        with patch.dict(os.environ, env, clear=True):
            lambda_handler({"Records": [record()]}, None)

        start = client.return_value.start_transcription_job

        start.assert_called_once()

        self.assertEqual(
            start.call_args.kwargs["OutputBucketName"],
            "other-text"
        )
