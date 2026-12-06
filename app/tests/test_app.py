import pytest

from domain_check import app as app_module


@pytest.fixture
def client(monkeypatch):
    blocked = {'doubleclick.net': 412}
    monkeypatch.setattr(app_module, 'lookup', lambda domain: blocked.get(domain))
    app_module.app.config['TESTING'] = True
    return app_module.app.test_client()


def test_health_does_not_touch_database(monkeypatch):
    def fail(domain):
        raise AssertionError('health check must not query the database')

    monkeypatch.setattr(app_module, 'lookup', fail)
    response = app_module.app.test_client().get('/health')
    assert response.status_code == 200
    assert response.get_data(as_text=True) == 'ok'


def test_home_shows_form_without_result(client):
    body = client.get('/').get_data(as_text=True)
    assert '<form' in body
    assert 'Blocked' not in body


def test_blocked_domain(client):
    body = client.get('/?domain=https://DoubleClick.net/x').get_data(as_text=True)
    assert 'doubleclick.net' in body
    assert 'Blocked' in body
    assert '412' in body


def test_unknown_domain(client):
    body = client.get('/?domain=example.com').get_data(as_text=True)
    assert 'Not on the list' in body


def test_invalid_domain(client):
    response = client.get('/?domain=not a domain')
    assert response.status_code == 400
    assert 'not a valid domain' in response.get_data(as_text=True)
