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
    ]
    payload: dict
