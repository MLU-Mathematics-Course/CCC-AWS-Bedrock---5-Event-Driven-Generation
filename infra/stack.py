"""Build the backend or the complete CloudFormation template without contacting AWS."""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MODEL = "amazon.nova-micro-v1:0"


def sub(value):
    return {"Fn::Sub": value}


def allow(actions, resource, **options):
    return dict(Effect="Allow", Action=actions, Resource=resource, **options)


def role(statements):
    return {
        "Type": "AWS::IAM::Role",
        "Properties": {
            "AssumeRolePolicyDocument": {
                "Version": "2012-10-17",
                "Statement": [{
                    "Effect": "Allow", "Principal": {"Service": "lambda.amazonaws.com"},
                    "Action": "sts:AssumeRole",
                }],
            },
            "Policies": [{
                "PolicyName": "Lesson5Execution",
                "PolicyDocument": {"Version": "2012-10-17", "Statement": statements},
            }],
        },
    }


def build(live=False):
    # Compute names from the stack to avoid dependence on bucket creation order.
    prefix = "${AWS::StackName}"
    audio = "arn:aws:s3:::" + prefix + "-audio"
    text = "arn:aws:s3:::" + prefix + "-text"
    profile = "arn:aws:bedrock:${AWS::Region}:${AWS::AccountId}:inference-profile/us." + MODEL
    models = [f"arn:aws:bedrock:{region}::foundation-model/{MODEL}"
              for region in ("us-east-1", "us-east-2", "us-west-2")]
    grants = {
        "Transcribe": [
            allow("s3:ListBucket", sub(audio)),
            allow("s3:GetObject", sub(audio + "/incoming/*")),
            # Transcribe also checks output access with a temporary object.
            allow("s3:PutObject", [sub(text + "/transcripts/*"),
                                   sub(text + "/.write_access_check_file.tmp")]),
            allow("transcribe:StartTranscriptionJob", "*", Condition={
                "StringEquals": {"transcribe:OutputBucketName": sub(prefix + "-text")},
                "StringLike": {"transcribe:OutputKey": "transcripts/*"},
            }),
        ],
        "Summarize": [
            allow("s3:GetObject", sub(text + "/transcripts/*-transcript.json")),
            allow("s3:PutObject", [sub(text + "/results.txt"), sub(text + "/summaries/*.txt")]),
            allow("bedrock:InvokeModel", sub(profile)),
            allow("bedrock:InvokeModel", models, Condition={
                "ArnEquals": {"bedrock:InferenceProfileArn": sub(profile)}
            }),
        ],
    }
    resources = {}
    outputs = {}
    for task, kind, folder, suffix in [
        ("Transcribe", "Audio", "incoming/", ".mp3"),
        ("Summarize", "Text", "transcripts/", "-transcript.json"),
    ]:
        name = sub(prefix + "-" + task.lower())
        bucket_name = prefix + "-" + kind.lower()
        bucket_id = kind + "Bucket"
        bucket = {
            "BucketName": sub(bucket_name),
            "PublicAccessBlockConfiguration": {
                "BlockPublicAcls": True, "IgnorePublicAcls": True,
                "BlockPublicPolicy": True, "RestrictPublicBuckets": True,
            },
            "BucketEncryption": {"ServerSideEncryptionConfiguration": [
                {"ServerSideEncryptionByDefault": {"SSEAlgorithm": "AES256"}}]},
        }
        resources[bucket_id] = {"Type": "AWS::S3::Bucket", "Properties": bucket}
        outputs[bucket_id] = {"Value": {"Ref": bucket_id}}
        resources[task + "Logs"] = {
            "Type": "AWS::Logs::LogGroup",
            "Properties": {
                "LogGroupName": sub("/aws/lambda/" + prefix + "-" + task.lower()),
                "RetentionInDays": 7,
            },
        }
        logs_arn = {"Fn::GetAtt": [task + "Logs", "Arn"]}
        resources[task + "Role"] = role(grants[task] + [
            allow(["logs:CreateLogStream", "logs:PutLogEvents"], logs_arn)
        ])
        if not live:
            continue
        source = ROOT / "src" / (task.lower() + ".py")
        code = source.read_text(encoding="utf-8")
        if "def lambda_handler(" not in code:
            raise ValueError(f"Missing handler in {source}")
        compile(code, str(source), "exec")
        env = {"S3BUCKETNAMETEXT": sub(prefix + "-text")}
        if task == "Transcribe":
            env["AUDIO_BUCKET"] = sub(prefix + "-audio")
        else:
            env["MODEL_ID"] = "us." + MODEL
        resources[task] = {
            "Type": "AWS::Lambda::Function",
            "Properties": {
                "FunctionName": name, "Runtime": "python3.12", "Handler": "index.lambda_handler",
                "Code": {"ZipFile": code}, "MemorySize": 256, "Timeout": 120,
                "Role": {"Fn::GetAtt": [task + "Role", "Arn"]},
                "Environment": {"Variables": env},
            },
        }
        arn = {"Fn::GetAtt": [task, "Arn"]}
        resources[task + "Permission"] = {
            "Type": "AWS::Lambda::Permission",
            "Properties": {
                "Action": "lambda:InvokeFunction", "FunctionName": arn,
                "Principal": "s3.amazonaws.com", "SourceAccount": {"Ref": "AWS::AccountId"},
                "SourceArn": sub("arn:aws:s3:::" + bucket_name),
            },
        }
        resources[bucket_id]["DependsOn"] = task + "Permission"
        bucket["NotificationConfiguration"] = {"LambdaConfigurations": [{
            "Event": "s3:ObjectCreated:*", "Function": arn,
            "Filter": {"S3Key": {"Rules": [
                {"Name": "prefix", "Value": folder}, {"Name": "suffix", "Value": suffix},
            ]}},
        }]}
        outputs[task + "Function"] = {"Value": {"Ref": task}}
    return {
        "AWSTemplateFormatVersion": "2010-09-09",
        "Description": "Lesson 5 | Event-driven generation",
        "Resources": resources, "Outputs": outputs,
    }


if __name__ == "__main__":
    if sys.argv[1:] not in (["backend"], ["live"]):
        raise SystemExit("Usage: python infra/stack.py backend|live")
    template = json.dumps(build(sys.argv[1] == "live"), indent=2)
    if len(template.encode()) + 1 > 51200:
        raise SystemExit("Template exceeds the direct CloudFormation size limit.")
    print(template)
