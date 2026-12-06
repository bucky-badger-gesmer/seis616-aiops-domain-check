import pytest

from domain_check.domains import normalize


@pytest.mark.parametrize(
    ('raw', 'expected'),
    [
        ('doubleclick.net', 'doubleclick.net'),
        ('  DoubleClick.NET  ', 'doubleclick.net'),
        ('https://ads.example.com/path?q=1', 'ads.example.com'),
        ('http://ads.example.com:8080', 'ads.example.com'),
        ('ads.example.com.', 'ads.example.com'),
        ('xn--bcher-kva.example', 'xn--bcher-kva.example'),
    ],
)
def test_normalize_accepts_domains(raw, expected):
    assert normalize(raw) == expected


@pytest.mark.parametrize(
    'raw',
    ['', '   ', 'localhost', 'not a domain', 'bad_char.com', '-start.com', 'a..b.com', 'x' * 64 + '.com', "x.com'; DROP TABLE domains;--"],
)
def test_normalize_rejects_non_domains(raw):
    assert normalize(raw) is None
