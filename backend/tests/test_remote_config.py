import json

from app.services.remote_config import publish_parameter, with_parameter


class FakeResponse:
    def __init__(self, body, headers=None):
        self._body = body
        self.headers = headers or {}

    def json(self):
        return self._body

    def raise_for_status(self):
        pass


class FakeSession:
    def __init__(self, template):
        self.template = template
        self.put_calls = []

    def get(self, url):
        return FakeResponse(self.template, {"ETag": "etag-7"})

    def put(self, url, data, headers):
        self.put_calls.append((url, json.loads(data), headers))
        return FakeResponse({"version": {"versionNumber": "8"}})


def test_only_server_url_changes_and_other_settings_stay():
    template = {
        "parameters": {"welcome_text": {"defaultValue": {"value": "hi"}}},
        "conditions": [{"name": "beta"}],
        "version": {"versionNumber": "7"},
    }
    updated = with_parameter(template, "server_url", "https://a.trycloudflare.com", "desc")
    assert updated["parameters"]["welcome_text"] == {"defaultValue": {"value": "hi"}}
    assert updated["parameters"]["server_url"]["defaultValue"]["value"] == "https://a.trycloudflare.com"
    assert updated["conditions"] == [{"name": "beta"}]
    assert "version" not in updated
    assert "server_url" not in template["parameters"], "original is not modified"


def test_publish_uses_the_etag_so_concurrent_edits_are_not_overwritten():
    session = FakeSession({"parameters": {}})
    version = publish_parameter(session, "pingme-19e19", "server_url", "https://b.trycloudflare.com", "d")
    url, body, headers = session.put_calls[0]
    assert version == "8"
    assert url.endswith("/projects/pingme-19e19/remoteConfig")
    assert headers["If-Match"] == "etag-7"
    assert body["parameters"]["server_url"]["defaultValue"]["value"] == "https://b.trycloudflare.com"
