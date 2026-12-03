from typing import Literal

from pydantic import BaseModel, Field


class SignalingMessage(BaseModel):
    to: str = Field(min_length=1, max_length=100)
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
        "video-state",  # camera turned on/off during a call
    ]
    payload: dict
