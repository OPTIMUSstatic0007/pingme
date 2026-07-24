from typing import Literal

from pydantic import BaseModel


class SignalingMessage(BaseModel):
    to: str
    type: Literal[
        "offer",
        "answer",
        "ice-candidate",
        "call-start",
        "call-end",
        "call",
        "accept",
        "reject",
        "cancel",
        "hangup",
    ]
    payload: dict
