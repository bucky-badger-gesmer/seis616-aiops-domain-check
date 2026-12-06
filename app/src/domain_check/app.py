from flask import Flask, render_template, request

from domain_check.db import lookup
from domain_check.domains import normalize

app = Flask(__name__)


@app.get('/health')
def health():
    # Load balancer health check. Deliberately skips the database so a busy
    # database shows up as slow lookups, not as every web server going unhealthy.
    return 'ok'


@app.get('/')
def index():
    raw = request.args.get('domain')
    if raw is None:
        return render_template('index.html')

    domain = normalize(raw)
    if domain is None:
        return render_template('index.html', raw=raw, error=True), 400

    return render_template('index.html', raw=raw, domain=domain, hits=lookup(domain), checked=True)
