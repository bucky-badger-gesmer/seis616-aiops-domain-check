"""Alarm -> AIOps agent -> email.

Subscribed to the alarm SNS topic. When the site-degraded alarm goes into
ALARM, this asks the AIOps agent (an AgentCore harness running Amazon Ergo) to
investigate, then emails its report to the approval topic. OK notifications
are ignored. The agent only suggests; it cannot change anything.
"""

import json
import os
import time
import uuid

import boto3

REPORT_HEADING = '## AIOps report'

agentcore = boto3.client(
    'bedrock-agentcore',
    config=boto3.session.Config(read_timeout=900, retries={'max_attempts': 0}),
)
sns = boto3.client('sns')


def handler(event, context):
    for record in event['Records']:
        alarm = json.loads(record['Sns']['Message'])
        if alarm.get('NewStateValue') != 'ALARM':
            print(f"Ignoring {alarm.get('AlarmName')} -> {alarm.get('NewStateValue')}")
            continue
        investigate(alarm)


def investigate(alarm):
    session_id = f'aiops-{uuid.uuid4()}'
    started = time.time()
    text, usage = invoke_agent(session_id, build_request(alarm))
    seconds = time.time() - started

    # The agent narrates while it works; the report is its final message.
    start = text.rfind(REPORT_HEADING)
    report = text[start:] if start >= 0 else text
    print(report)

    footer = (
        '\n\n---\n'
        f"Agent: AgentCore harness {os.environ['HARNESS_ARN'].rsplit('/', 1)[-1]}, "
        f"model {os.environ['MODEL_ID']}\n"
        f'Session: {session_id}, {seconds:.0f} s, usage {json.dumps(usage)}\n'
        'The agent only suggests. Changes go through the delivery pipeline, '
        'with AI code review and your approval.'
    )
    sns.publish(
        TopicArn=os.environ['REPORT_TOPIC_ARN'],
        Subject=f"AIOps suggestion: {alarm['AlarmName']}"[:100],
        Message=report + footer,
    )


def build_request(alarm):
    repo = os.environ['REPO_RAW_URL']
    return (
        'This CloudWatch alarm notification just arrived:\n\n'
        f'```json\n{json.dumps(alarm, indent=2)}\n```\n\n'
        'Environment:\n'
        f"- Region: {os.environ['AWS_REGION']}\n"
        f"- Load balancer ARN suffix (CloudWatch dimension LoadBalancer): {os.environ['ALB_ARN_SUFFIX']}\n"
        f"- Web Auto Scaling group: {os.environ['WEB_ASG_NAME']}\n"
        f"- Database EC2 instance: {os.environ['DB_INSTANCE_ID']} (MySQL 8.4)\n"
        f"- Alarm names start with: {os.environ['ALARM_PREFIX']}\n"
        f'- Terraform: {repo}/infra/main.tf, {repo}/infra/alarms.tf, '
        f'{repo}/infra/variables.tf\n'
        f'- App database code: {repo}/app/src/domain_check/db.py\n\n'
        'Investigate and write your report.'
    )


def invoke_agent(session_id, request):
    response = agentcore.invoke_harness(
        harnessArn=os.environ['HARNESS_ARN'],
        runtimeSessionId=session_id,
        messages=[{'role': 'user', 'content': [{'text': request}]}],
    )
    parts, usage = [], {'inputTokens': 0, 'outputTokens': 0}
    for event in response['stream']:
        if 'contentBlockDelta' in event:
            delta = event['contentBlockDelta']['delta']
            if 'text' in delta:
                parts.append(delta['text'])
            elif 'toolUse' in delta:
                print('tool:', str(delta['toolUse'].get('input', ''))[:300])
        elif 'metadata' in event:
            for key in usage:
                usage[key] += event['metadata'].get('usage', {}).get(key, 0)
        elif 'messageStop' in event:
            # Separate messages so the report heading starts on its own line.
            parts.append('\n')
    return ''.join(parts), usage
