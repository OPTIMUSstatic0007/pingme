"""Publish values to Firebase Remote Config (used by scripts/go_live.py).

Only the given parameter is changed; everything else in the template is
kept. The write uses the template's ETag so a concurrent edit is never
silently overwritten.
"""

import json

REMOTE_CONFIG_SCOPE = "https://www.googleapis.com/auth/firebase.remoteconfig"


def remote_config_url(project_id: str) -> str:
    return f"https://firebaseremoteconfig.googleapis.com/v1/projects/{project_id}/remoteConfig"


def with_parameter(template: dict, key: str, value: str, description: str) -> dict:
    """Copy of the template with one string parameter set."""
    updated = json.loads(json.dumps(template))
    updated.setdefault("parameters", {})[key] = {
        "defaultValue": {"value": value},
        "description": description,
        "valueType": "STRING",
    }
    updated.pop("version", None)  # the server assigns the new version
    return updated


def publish_parameter(session, project_id: str, key: str, value: str, description: str) -> str:
    """Set one Remote Config parameter. Returns the new template version."""
    url = remote_config_url(project_id)
    current = session.get(url)
    current.raise_for_status()
    template = with_parameter(current.json(), key, value, description)
    response = session.put(
        url,
        data=json.dumps(template),
        headers={"If-Match": current.headers["ETag"], "Content-Type": "application/json; UTF8"},
    )
    response.raise_for_status()
    return str(response.json().get("version", {}).get("versionNumber", "?"))


def authorized_session(credentials_file: str):
    from google.auth.transport.requests import AuthorizedSession
    from google.oauth2 import service_account

    credentials = service_account.Credentials.from_service_account_file(
        credentials_file, scopes=[REMOTE_CONFIG_SCOPE]
    )
    return AuthorizedSession(credentials), credentials.project_id
