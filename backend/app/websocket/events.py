# Close codes sent to clients.
CLOSE_UNAUTHORIZED = 4401
CLOSE_POLICY_VIOLATION = 1008  # rate limit exceeded
CLOSE_MESSAGE_TOO_BIG = 1009
CLOSE_UNSUPPORTED_DATA = 1003

# How long a client has to send its auth frame when it cannot set headers.
AUTH_TIMEOUT_SECONDS = 10

# Per-connection message limit. A call setup sends a burst of ICE candidates,
# so this is generous.
WS_MESSAGE_LIMIT = 120
WS_MESSAGE_WINDOW_SECONDS = 10
