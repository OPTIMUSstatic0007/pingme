from typing import Literal

from pydantic import BaseModel, Field


class DeviceRegister(BaseModel):
    token: str = Field(min_length=1, max_length=4096)
    platform: Literal["android", "ios"] = "android"


class DeviceUnregister(BaseModel):
    token: str = Field(min_length=1, max_length=4096)
