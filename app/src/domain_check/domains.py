import re
from urllib.parse import urlsplit

# One DNS label: 1 to 63 letters, digits or hyphens, not starting or ending with a hyphen.
_LABEL = re.compile(r'^(?!-)[a-z0-9-]{1,63}(?<!-)$')


def normalize(raw: str) -> str | None:
    """Turn what a visitor typed into a bare domain, or None if it isn't one.

    Accepts full URLs ("https://ads.example.com/x") and strips the scheme,
    path, port and a trailing dot. Requires at least two labels.
    """
    text = raw.strip().lower()
    if '://' in text:
        text = urlsplit(text).hostname or ''
    else:
        text = text.split('/', 1)[0].split(':', 1)[0]
    text = text.rstrip('.')

    labels = text.split('.')
    if len(text) > 253 or len(labels) < 2:
        return None
    if not all(_LABEL.match(label) for label in labels):
        return None
    return text
