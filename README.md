# Event-Driven Generation with Amazon Bedrock

A serverless pipeline that turns an uploaded audio file into an AI-written summary, with no servers to manage and no manual steps between upload and result.

Drop an MP3 into an S3 bucket and the pipeline does the rest:

1. **Amazon S3** receives the audio and fires an event.
2. **AWS Lambda (transcribe)** starts an **Amazon Transcribe** job with speaker labels.
3. Transcribe writes a JSON transcript to a second S3 bucket, which fires another event.
4. **AWS Lambda (summarize)** reads the transcript, asks **Amazon Bedrock** (Amazon Nova Micro) for a summary, and writes it back to S3.

This is Lesson 5 of the course *Serverless LLM Applications with Amazon Bedrock*.

```
 incoming/*.mp3            transcripts/*-transcript.json
┌─────────────┐  event  ┌────────────────┐        ┌─────────────┐  event  ┌────────────────┐  Bedrock   ┌──────────────────────┐
│ Audio bucket│ ──────▶ │ Transcribe     │ ─────▶ │ Text bucket │ ──────▶ │ Summarize      │ ─────────▶ │ results.txt          │
│             │         │ Lambda         │ Amazon │             │         │ Lambda         │ Nova Micro │ summaries/<job>.txt  │
└─────────────┘         └────────────────┘Transcribe└────────────┘         └────────────────┘            └──────────────────────┘
```

## What gets deployed

| Piece | Created by | Notes |
| --- | --- | --- |
| Audio bucket and text bucket | CloudFormation (`infra/stack.py`) | Private, SSE-S3 encryption, all public access blocked |
| Two CloudWatch log groups | CloudFormation | Seven-day retention |
| Two least-privilege IAM roles | CloudFormation | One per Lambda, scoped to specific prefixes (see below) |
| Two Lambda functions | `scripts/deploy.sh` | Python 3.13, code from `src/` |
| Two S3 event triggers | `scripts/deploy.sh` | `incoming/*.mp3` and `transcripts/*.json` |

Resource names derive from the stack name, for example `lesson5-<id>-audio`, `lesson5-<id>-text`, `lesson5-<id>-transcribe` and `lesson5-<id>-summarize`.

### Bucket layout

```
<stack>-audio/
  staging/dialog.mp3          # parked copy of the sample audio (does not trigger anything)
  incoming/<name>.mp3         # uploads here start the pipeline

<stack>-text/
  transcripts/<job>-transcript.json   # written by Amazon Transcribe
  results.txt                         # latest summary
  summaries/<job>.txt                 # one summary per transcript
```

### Least-privilege permissions

- **Transcribe role:** read `incoming/*` in the audio bucket, write `transcripts/*` in the text bucket, and start Transcribe jobs only for that output bucket and prefix.
- **Summarize role:** read `transcripts/*-transcript.json`, write only `results.txt` and `summaries/*.txt`, and invoke only the one Bedrock model through its inference profile.

## Repository layout

```
infra/stack.py            CloudFormation template (buckets, log groups, roles)
src/transcribe.py         Lambda: start a Transcribe job for each new MP3
src/summarize.py          Lambda: summarize each transcript with Bedrock
tests/                    Unit tests, with AWS calls mocked (21 tests)
scripts/
  private.sh              Check that private paths are gitignored
  configure.sh, env.sh    Create and load the private .env settings
  backend.sh              Build, validate and create the CloudFormation stack
  verify_backend.py       Read back the stack resources and compare to the template
  stage.sh                Check, upload and verify the sample MP3 in S3
  deploy.sh               Package and deploy the Lambdas and S3 triggers
  checkpoint.sh           Commit and push named files after you review the diff
  cleanup.py              Optional inventory-and-remove helper
docs/validation.md        Environment validation notes
```

## Prerequisites

- An AWS account with permission to use CloudFormation, IAM, S3, Lambda, Transcribe, CloudWatch Logs and Bedrock in `us-west-2`.
- Access to the Amazon Nova Micro model enabled in Bedrock for that region.
- Python 3.13, the AWS CLI v2, and a shell with a virtual environment.
- A sample MP3 at `data/dialog.mp3` (about 1 MB; the `data/` folder is gitignored).

If your identity cannot create IAM roles or CloudFormation stacks, an administrator needs to grant those permissions, or deploy the template for you.

## Setup

```bash
git clone https://github.com/MLU-Mathematics-Course/CCC-AWS-Bedrock---5-Event-Driven-Generation.git
cd CCC-AWS-Bedrock---5-Event-Driven-Generation

python -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

bash scripts/private.sh        # confirms .env, .venv, data/, output/, build/ are ignored
bash scripts/configure.sh      # writes a private .env (permissions 600) with a unique stack name
source scripts/env.sh
```

`configure.sh` picks a stack name of the form `lesson5-<12 hex characters>`. Your `.env` is never committed.

## Run the pipeline

### 1. Run the tests

```bash
python -m unittest discover -s tests -q
```

### 2. Create the backend

```bash
bash scripts/backend.sh plan      # builds build/backend.json and validates it (read-only)
bash scripts/backend.sh create    # creates the CloudFormation stack
PYTHONPATH=. python scripts/verify_backend.py
```

Expected: `PASS: 6/6 Step 5 resources verified.`

If you prefer the raw CLI, this is equivalent:

```bash
aws cloudformation create-stack --region us-west-2 --stack-name "$STACK" \
  --template-body file://build/backend.json --capabilities CAPABILITY_IAM
aws cloudformation wait stack-create-complete --region us-west-2 --stack-name "$STACK"
```

### 3. Stage the sample audio

```bash
cp "data/dialog copy.mp3" data/dialog.mp3     # only if your file has a different name
bash scripts/stage.sh check
bash scripts/stage.sh upload
bash scripts/stage.sh verify                  # byte-for-byte match with the local file
```

The file lands at `staging/dialog.mp3`, which does not trigger the pipeline.

### 4. Deploy the Lambdas and triggers

```bash
bash scripts/deploy.sh plan       # prints the names it will use (read-only)
bash scripts/deploy.sh apply
```

`deploy.sh` reads the bucket and role names from the stack, packages `src/transcribe.py` and `src/summarize.py`, creates or updates both functions, grants S3 permission to invoke them, and installs the two S3 notifications. It also looks up the Bedrock model from `infra/stack.py`, so the Lambda can never ask for a model its role forbids.

After this step `verify_backend.py` reports the buckets as having Lambda triggers, which is expected.

### 5. Trigger it

```bash
AUDIO=<stack>-audio; TEXT=<stack>-text
aws s3 cp s3://$AUDIO/staging/dialog.mp3 s3://$AUDIO/incoming/dialog.mp3 --region us-west-2

# wait about 1 to 2 minutes
aws s3 ls s3://$TEXT/ --recursive --region us-west-2
aws s3 cp s3://$TEXT/results.txt - --region us-west-2
```

Typical output is a short overview, a list of key topics, and a list of action items for the conversation in the audio.

### 6. Watch the logs

```bash
aws logs tail /aws/lambda/<stack>-transcribe --since 1h --region us-west-2
aws logs tail /aws/lambda/<stack>-summarize  --since 1h --region us-west-2
```

Both functions emit structured JSON log lines: `transcription_started` and `summary_written`.

## Configuration

| Setting | Where | Used by |
| --- | --- | --- |
| `INPUT_BUCKET`, `OUTPUT_BUCKET` | Transcribe Lambda environment | Which buckets to read audio from and write transcripts to |
| `BEDROCK_MODEL_ID` | Summarize Lambda environment (required) | Bedrock inference profile, `us.amazon.nova-micro-v1:0` |
| `STACK`, `AWS_REGION`, `LAB_ACCOUNT` | Local `.env` | Scripts in `scripts/` |

Lambda sizing: transcribe uses 256 MB and a 60 second timeout; summarize uses 512 MB and a 300 second timeout.

## Design notes

- **Idempotent transcription.** Job names are derived from the object so a repeated S3 event reuses the existing job instead of starting a duplicate.
- **No trigger loops.** The summarize Lambda writes to `results.txt` and `summaries/`, outside the `transcripts/` prefix it listens on. It also checks that each key ends in `-transcript.json`, so Transcribe's temporary write-check file is ignored.
- **Fail loudly.** Access errors from Transcribe or Bedrock propagate, so Lambda marks the invocation as failed instead of hiding the problem.
- **Safe scripts.** Every script that writes to AWS or Git has a read-only mode or a confirmation step first.
- **Private by default.** `.env`, `.venv/`, `data/`, `output/` and `build/` are gitignored, and `scripts/private.sh` checks that before commits.

## Testing

```bash
python -m unittest discover -s tests -v
```

| File | Covers |
| --- | --- |
| `tests/test_transcribe.py` | Job request, key and bucket filters, batches, repeated events, access errors, empty events, alternate bucket names |
| `tests/test_summarize.py` | Transcript parsing with and without speaker labels, ignored keys, URL-encoded keys, both output files, batches, a missing model ID, Bedrock failures |

All AWS clients are mocked, so the tests run offline and cost nothing.

## Cleaning up

Everything here is cheap while idle, but it stays in your account until removed. Remove the Lambdas and triggers first, then empty the buckets, then delete the stack:

```bash
STACK=<your stack name>; REGION=us-west-2
for b in $STACK-audio $STACK-text; do
  aws s3api put-bucket-notification-configuration --bucket $b --notification-configuration '{}' --region $REGION
done
for f in $STACK-transcribe $STACK-summarize; do
  aws lambda delete-function --function-name $f --region $REGION
done
aws s3 rm s3://$STACK-audio --recursive --region $REGION
aws s3 rm s3://$STACK-text  --recursive --region $REGION
aws cloudformation delete-stack --stack-name $STACK --region $REGION
aws cloudformation wait stack-delete-complete --stack-name $STACK --region $REGION
```

## Troubleshooting

| Symptom | Likely cause |
| --- | --- |
| `AccessDenied` on `ValidateTemplate` or `create-stack` | Your identity lacks CloudFormation or IAM permissions |
| `ModuleNotFoundError: No module named 'infra'` | Run Python scripts from the repo root with `PYTHONPATH=.` |
| Nothing appears in the text bucket | Check the transcribe Lambda log, and that the file went to `incoming/` and ends in `.mp3` |
| Summary step fails with a Bedrock access error | Enable the Nova Micro model in Bedrock for `us-west-2` |
| Stack delete fails | A bucket is not empty, or a trigger or Lambda was left behind; follow the cleanup order above |

## License

MIT. See `LICENSE`.
