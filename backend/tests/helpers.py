from uuid import uuid4

PASSWORD = "correct-horse-battery"


def new_user(client) -> dict:
    """Register + log in. Returns user fields plus tokens and auth headers."""
    tag = uuid4().hex[:10]
    email = f"t_{tag}@example.com"
    user = client.post(
        "/auth/register",
        json={"email": email, "username": f"t_{tag}", "password": PASSWORD},
    )
    assert user.status_code == 201, user.text
    tokens = client.post("/auth/login", json={"email": email, "password": PASSWORD}).json()
    return {
        **user.json(),
        **tokens,
        "headers": {"Authorization": f"Bearer {tokens['access_token']}"},
    }

