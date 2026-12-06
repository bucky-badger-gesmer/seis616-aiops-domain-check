# /// script
# requires-python = ">=3.13"
# dependencies = ["boto3==1.44.19"]
# ///
"""AI coding agent review of infra/ using a model on Amazon Bedrock.

Run from the repo root:  uv run --script review/review.py
Prints the review (Markdown) to stdout; model, token usage and timing to stderr.

Environment:
  BEDROCK_MODEL_ID  model or inference profile (default: us.amazon.ergo-1.0)
  AWS_REGION        Bedrock region (CodeBuild sets this)
"""

import os
import sys
import time
from pathlib import Path

import boto3
from botocore.config import Config

ROOT = Path(__file__).resolve().parent.parent
MODEL_ID = os.environ.get('BEDROCK_MODEL_ID', 'us.amazon.ergo-1.0')


def infra_files() -> str:
    parts = []
    for path in sorted((ROOT / 'infra').rglob('*')):
        if path.is_file() and '.terraform' not in path.parts and path.suffix in {'.tf', '.tftpl', '.sh'}:
            rel = path.relative_to(ROOT)
            parts.append(f'### {rel}\n\n```\n{path.read_text()}\n```')
    return '\n\n'.join(parts)


def main() -> None:
    system_prompt = (ROOT / 'review' / 'prompt.md').read_text()
    user_message = f'Review the infrastructure in this commit.\n\n{infra_files()}'

    client = boto3.client(
        'bedrock-runtime',
        config=Config(read_timeout=300, retries={'max_attempts': 4, 'mode': 'standard'}),
    )
    started = time.monotonic()
    response = client.converse(
        modelId=MODEL_ID,
        system=[{'text': system_prompt}],
        messages=[{'role': 'user', 'content': [{'text': user_message}]}],
        # Reasoning models spend much of this budget thinking before they answer:
        # at 8,000 Ergo stopped mid-review. 32,000 costs at most about $0.10.
        inferenceConfig={'maxTokens': 32000},
    )
    elapsed = time.monotonic() - started

    # Keep only the answer; reasoning blocks are redacted and not shown.
    text = '\n'.join(block['text'] for block in response['output']['message']['content'] if 'text' in block)
    if not text.strip():
        sys.exit(f'{MODEL_ID} returned no review text (stop reason: {response.get("stopReason")})')

    print(text.strip())
    if response.get('stopReason') == 'max_tokens':
        print('\n_(Review cut off: the model reached its output token limit.)_')
    usage = response['usage']
    print(
        f'model={MODEL_ID} input_tokens={usage["inputTokens"]} output_tokens={usage["outputTokens"]} '
        f'seconds={elapsed:.1f} stop_reason={response.get("stopReason")}',
        file=sys.stderr,
    )


if __name__ == '__main__':
    main()
