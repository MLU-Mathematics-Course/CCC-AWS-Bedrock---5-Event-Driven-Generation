"""Optional. Inventory the lab, request confirmation, then remove only recognized lab data."""
import os
import re
import boto3


def cleanup():
    stack = os.environ["STACK"]
    owner = os.environ["LAB_ACCOUNT"]
    if not re.fullmatch("lesson5-[a-f0-9]{12}", stack):
        raise SystemExit("Unexpected stack name.")
    if boto3.client("sts").get_caller_identity()["Account"] != owner:
        raise SystemExit("Wrong AWS account.")
    cf, s3 = boto3.client("cloudformation"), boto3.client("s3")
    details = cf.describe_stacks(StackName=stack)["Stacks"][0]
    names = {o["OutputKey"]: o["OutputValue"] for o in details["Outputs"]}
    if details["Description"] != "Lesson 5 | Event-driven generation":
        raise SystemExit("Unexpected stack. No changes.")
    if details["StackStatus"] not in ("CREATE_COMPLETE", "UPDATE_COMPLETE", "UPDATE_ROLLBACK_COMPLETE"):
        raise SystemExit("Check stack state first.")
    print("Stack to delete:", details["StackId"])
    objects = []
    for label, kind, pattern in [
        ("AudioBucket", "audio", r"staging/dialog\.mp3|incoming/[a-f0-9-]{36}/dialog\.mp3"),
        ("TextBucket", "text", r"results\.txt|summaries/transcription-job-[a-f0-9-]{36}\.txt|"
         r"transcripts/transcription-job-[a-f0-9-]{36}-transcript\.json|"
         r"(transcripts/)?\.write_access_check_file\.tmp"),
    ]:
        bucket = names[label]
        if bucket != stack + "-" + kind:
            raise SystemExit("Unexpected bucket. No changes.")
        args = {"Bucket": bucket, "ExpectedBucketOwner": owner}
        if s3.get_bucket_versioning(**args).get("Status"):
            raise SystemExit("Versioning detected. Review this bucket manually.")
        for page in s3.get_paginator("list_objects_v2").paginate(**args):
            for item in page.get("Contents", []):
                key = item["Key"]
                print(bucket, key, item["Size"], "bytes")
                if not re.fullmatch(pattern, key):
                    raise SystemExit("Unrecognized object. No changes.")
                objects.append((args, key))
    print("Also deletes the stack's functions, triggers, roles and CloudWatch log groups.")
    if input(f"Type DELETE {stack} to delete these lab resources: ") != "DELETE " + stack:
        raise SystemExit("Cancelled. No changes.")
    for args, key in objects:
        s3.delete_object(**args, Key=key)
    cf.delete_stack(StackName=details["StackId"])
    cf.get_waiter("stack_delete_complete").wait(StackName=details["StackId"])
    print("Stack deleted. GitHub and local files are unchanged.")


if __name__ == "__main__":
    cleanup()
